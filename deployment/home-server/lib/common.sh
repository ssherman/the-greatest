# deployment/home-server/lib/common.sh
# shellcheck shell=bash
# shellcheck disable=SC2034 # HOST_STATE is read by provision, which sources this file
# Logging, change tracking and the SSH plumbing every provision step uses.

HS_DIR="${HS_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
REPO_ROOT="${REPO_ROOT:-$(cd "$HS_DIR/../.." && pwd)}"
CHANGES=()
# Where provision keeps its own state on the host (tunnels flag, tracked ref).
HOST_STATE=/etc/the-greatest-home-server
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ServerAliveCountMax=4)

log() { printf '==> %s\n' "$*" >&2; }
die() { printf 'provision: %s\n' "$*" >&2; exit 1; }
note_change() { CHANGES+=("$1"); log "changed: $1"; }

# new_tmpdir <var>: a temp dir (it holds rendered secrets or addresses) that is
# removed on any exit, die included. One shared list and one EXIT trap, so
# callers cannot replace each other's cleanup. Not a $(...) call: the list
# must be updated in the calling shell.
CLEANUP_DIRS=()
cleanup_dirs() { if [ "${#CLEANUP_DIRS[@]}" -gt 0 ]; then rm -rf "${CLEANUP_DIRS[@]}"; fi; }
new_tmpdir() {
  local d; d="$(mktemp -d)" || die "mktemp failed"
  CLEANUP_DIRS+=("$d")
  trap cleanup_dirs EXIT
  printf -v "$1" '%s' "$d"
}

# shellcheck disable=SC2029 # the command is built on the client on purpose
# A fixed locale: sshd accepts the client's LC_*, and an unsupported one makes
# perl warn on stderr, which provision parses and treats as failure.
on_host() { ssh "${SSH_OPTS[@]}" "root@$PVE_HOST" "export LC_ALL=C LANG=C;" "$@"; }

# host_file_matches <local> <remote>: true when the remote file has the same bytes.
host_file_matches() {
  local want have
  want="$(sha256sum <"$1" | cut -d' ' -f1)"
  have="$(on_host "sha256sum 2>/dev/null < '$2' | cut -d' ' -f1" || true)"
  [ "$want" = "$have" ]
}

# put_host <local> <remote> [mode]: write only when different; records a change.
# /etc/pve is the cluster filesystem: no chmod there, and no temp file + rename.
put_host() {
  local src=$1 dest=$2 mode=${3:-0644}
  host_file_matches "$src" "$dest" && return 0
  case "$dest" in
    /etc/pve/*) on_host "cat > '$dest'" <"$src" ;;
    # Written under umask 077, so the bytes never sit in a file wider than 0600;
    # a .new left by an earlier failed run goes first, since `>` keeps its mode.
    *) on_host "mkdir -p '$(dirname "$dest")' && rm -f '$dest.new' && (umask 077 && cat > '$dest.new') &&
      chmod $mode '$dest.new' && mv '$dest.new' '$dest'" <"$src" ;;
  esac
  note_change "$dest"
}

# load_secrets: secrets/home-server.env -> exported variables. Parsed, not
# eval'ed: a value is data, never shell. The key ends at the first `=` and the
# value is the rest of the line, verbatim: a tunnel token is base64 ending in
# `=`, which `IFS='=' read` would drop.
load_secrets() {
  local file="$REPO_ROOT/secrets/home-server.env" line key value
  [ -f "$file" ] || die "missing $file"
  local plain
  plain="$(sops -d "$file")" || die "could not decrypt $file (is SOPS_AGE_KEY_FILE set?)"
  while IFS= read -r line; do
    [[ "$line" == *=* ]] || continue
    key="${line%%=*}" value="${line#*=}"
    if [[ "$key" =~ ^[A-Z][A-Z0-9_]*$ ]]; then export "$key=$value"; fi
  done <<<"$plain"
}

# valid_ref <ref>: a git ref safe to put in `git clone --branch`, a remote
# shell string, YAML and the VMs' sourced env file.
valid_ref() { [[ "$1" =~ ^[A-Za-z0-9._/-]+$ ]] && [[ "$1" != -* ]]; }

# tunnel_roles: the selected host's roles that can have a tunnel, one per line. pgverify runs no
# always-on service, so it never has one.
tunnel_roles() {
  local role
  for role in ${HOST_ROLES:-}; do
    if [ "$role" != pgverify ]; then echo "$role"; fi
  done
}

# role_tunnel_on <role>: whether the role's tunnel is on, from TUNNEL_ROLES_ON (set by load_host_state).
role_tunnel_on() { [[ " ${TUNNEL_ROLES_ON:-} " == *" $1 "* ]]; }

# load_host_state [ref]: the ref the VMs track and which roles have their tunnel on, both kept on the
# host so any machine running provision sees the same answer. A tunnel is on when the host has
# $HOST_STATE/tunnel-enabled.<role>.
load_host_state() {
  local role files="" listing
  on_host "mkdir -p $HOST_STATE"
  if [ -n "${1:-}" ]; then
    valid_ref "$1" || die "invalid --ref '$1' (letters, digits and . _ / - only)"
    on_host "printf '%s\n' '$1' > $HOST_STATE/repo-ref"
  fi
  REPO_REF="$(on_host "cat $HOST_STATE/repo-ref 2>/dev/null || echo main")"
  valid_ref "$REPO_REF" || die "$HOST_STATE/repo-ref on the host is not a valid ref; set one with --ref"
  # The old host-wide flag meant every tunnel role was on. It is turned into per-role files once, and the
  # marker records that. The flag itself is never deleted or changed: a checkout older than --host reads a
  # missing flag as "tunnels off" and its next run, --verify included, would take cloudflared off every VM.
  # One command creates the files and then the marker, so a failure part-way leaves no marker and the next
  # run repeats it. After the marker only the per-role files decide.
  for role in $(tunnel_roles); do files="$files $HOST_STATE/tunnel-enabled.$role"; done
  on_host "if [ -f $HOST_STATE/tunnels-enabled ] && [ ! -f $HOST_STATE/tunnels-migrated ]; then ${files:+touch$files && }touch $HOST_STATE/tunnels-migrated; fi"
  listing="$(on_host "ls $HOST_STATE")" || die "could not read $HOST_STATE on the host"
  TUNNEL_ROLES_ON=""
  for role in $(tunnel_roles); do
    if grep -qx "tunnel-enabled.$role" <<<"$listing"; then TUNNEL_ROLES_ON="${TUNNEL_ROLES_ON:+$TUNNEL_ROLES_ON }$role"; fi
  done
  export REPO_REF TUNNEL_ROLES_ON
}

# running_foreign_vmids: the running VMIDs other than those of the selected host's roles (guests
# provision did not create). pgverify's VMID counts whether or not it is enabled. Fails if the host
# cannot be asked.
running_foreign_vmids() {
  local out role own=""
  out="$(on_host "qm list")" || return 1
  for role in ${HOST_ROLES:-}; do own="$own $(role_vmid "$role")"; done
  printf '%s\n' "$out" | awk -v own="$own" 'BEGIN { n = split(own, a, " "); for (i = 1; i <= n; i++) skip[a[i]] = 1 }
    $3 == "running" && !($1 in skip) {print $1}'
}

# assert_foreign_guests_running <ids>: die if any of them stopped.
assert_foreign_guests_running() {
  local id
  for id in $1; do
    on_host "qm status $id | grep -q running" || die "pre-existing guest $id is no longer running; provision never touches it, look at: qm status $id"
  done
}

report_changes() {
  if [ "${#CHANGES[@]}" = 0 ]; then log "no changes"; else log "${#CHANGES[@]} change(s): ${CHANGES[*]}"; fi
}
