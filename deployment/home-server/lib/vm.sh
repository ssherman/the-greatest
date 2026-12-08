# deployment/home-server/lib/vm.sh
# shellcheck shell=bash
# shellcheck disable=SC2034 # the spec variables and image constants are read by provision, which sources this file
# The VMs: their shape (spec §5), what they are told at first boot, and
# their creation, rebuild and settings.

DEBIAN_IMAGE=debian-13-genericcloud-amd64.qcow2
DEBIAN_IMAGE_DIR=https://cloud.debian.org/images/cloud/trixie/latest
SSH_PUBKEY_FILE="${SSH_PUBKEY_FILE:-$HOME/.ssh/id_ed25519.pub}"

# Storage names come from secrets/home-server.env (spec §12). Functions, not
# assignments: the secrets are loaded after this file is sourced.
vm_storage() { printf '%s' "${VM_STORAGE:-local-lvm}"; }
data_storage() { printf '%s' "${DATA_STORAGE:-$(vm_storage)}"; }
image_storage() { printf '%s' "${IMAGE_STORAGE:-local}"; }

# vm_spec <role>: the role's shape. CORES and MEM are the defaults below unless the selected host's
# file sets HOST_<ROLE>_CORES / HOST_<ROLE>_MEM, so a smaller or larger host sizes its VMs itself.
vm_spec() {
  local var
  case "$1" in
    ol)
      VMID=110 NAME=ol CORES=12 MEM=24576 OSDISK=32 DATADISK=300
      NET="virtio,bridge=vmbr0,firewall=1" IPCONFIG="ip=dhcp,ip6=auto" NAMESERVER="" STARTUP="order=1" ;;
    fetcher)
      # 8 vCPUs and 12 GB: compose.fetcher.yml runs six browsers under a 9216m limit. It was 4 vCPUs
      # and 6 GB for three browsers under 4608m until 2026-12-08.
      VMID=120 NAME=fetcher CORES=8 MEM=12288 OSDISK=40 DATADISK=0
      NET="virtio,bridge=vmbr1,firewall=1" IPCONFIG="ip=10.20.0.10/24,gw=10.20.0.1"
      NAMESERVER="1.1.1.1 1.0.0.1" STARTUP="order=2" ;;
    worldcat)
      VMID=130 NAME=worldcat CORES=2 MEM=4096 OSDISK=32 DATADISK=40
      NET="virtio,bridge=vmbr0,firewall=1" IPCONFIG="ip=dhcp,ip6=auto" NAMESERVER="" STARTUP="order=3" ;;
    wikidata)
      # The Wikidata exact-lookup API and its weekly build (docs/features/wikidata-data-service.md).
      # 16 GB: compose.wikidata.yml caps the build at 10 GB and the API at 4 GB, and both can run at once.
      # It was 12 GB while the API had 1 GB, which was OOM-killed about 75 times an hour under the author
      # enrichment's load (2026-12-08). The 400 GB data disk holds the ~157 GB dump download and two built
      # versions.
      VMID=150 NAME=wikidata CORES=8 MEM=16384 OSDISK=32 DATADISK=400
      NET="virtio,bridge=vmbr0,firewall=1" IPCONFIG="ip=dhcp,ip6=auto" NAMESERVER="" STARTUP="order=5" ;;
    pgverify)
      # The nightly Postgres restore check: real user data on an isolated, outbound-only network
      # (spec §9). Addressed like the fetcher, behind its own host firewall file (140.fw). The data disk
      # holds the restored cluster and 26 sets of dumps (14 daily, 12 monthly), at about 7.6 GB a set.
      VMID=140 NAME=pgverify CORES=4 MEM=8192 OSDISK=32 DATADISK=400
      NET="virtio,bridge=vmbr1,firewall=1" IPCONFIG="ip=10.20.0.20/24,gw=10.20.0.1"
      NAMESERVER="1.1.1.1 1.0.0.1" STARTUP="order=4" ;;
    *) die "unknown VM role '$1'" ;;
  esac
  var="HOST_${1^^}_CORES"; [ -z "${!var:-}" ] || CORES="${!var}"
  var="HOST_${1^^}_MEM"; [ -z "${!var:-}" ] || MEM="${!var}"
}

# role_vmid <role>: the role's VMID. A subshell, so the caller's VMID, CORES and the rest stay as they were.
role_vmid() { (vm_spec "$1"; printf '%s\n' "$VMID"); }

# managed_roles: the VMs a plain provision and --verify act on: the selected host's roles, in its file's
# order. pgverify stays off until the Postgres
# migration's step 7 sets PGVERIFY_ENABLED=1 in secrets/home-server.env: before there is real data in the
# repo, its timer would only produce alerts (docs/features/postgres-server.md).
pgverify_enabled() { [ "${PGVERIFY_ENABLED:-0}" = 1 ]; }
managed_roles() {
  local role
  for role in ${HOST_ROLES:-}; do
    if [ "$role" = pgverify ] && ! pgverify_enabled; then continue; fi
    echo "$role"
  done
}

# pgverify_env_check: the values only pgverify gets are sourced as shell by the VM's scripts, so a
# value with a space, quote, $, & or ; would run. Passwords and URLs here never need those characters.
pgverify_env_check() {
  local name
  # A blank ping URL is a no-op in hc_ping, so a failed restore check would be silent.
  [ -n "${HC_PGVERIFY:-}" ] || die "HC_PGVERIFY is blank in secrets/home-server.env; the pgverify VM must not run without its alert"
  # The dump bucket is on R2. With no endpoint the aws CLI would send the dumps to AWS instead.
  if [ "${PGVERIFY_UPLOAD_ENABLED:-0}" = 1 ] && [ -z "${PGVERIFY_DUMP_ENDPOINT:-}" ]; then
    die "PGVERIFY_UPLOAD_ENABLED=1 but PGVERIFY_DUMP_ENDPOINT is blank in secrets/home-server.env"
  fi
  # Two endpoint forms: the aws CLI needs the scheme, pgBackRest must not have one.
  if [ -n "${PGVERIFY_DUMP_ENDPOINT:-}" ] && [[ ! "$PGVERIFY_DUMP_ENDPOINT" =~ ^https:// ]]; then
    die "PGVERIFY_DUMP_ENDPOINT in secrets/home-server.env must start with https://"
  fi
  case "${PGVERIFY_REPO_ENDPOINT:-}" in
    *://*) die "PGVERIFY_REPO_ENDPOINT in secrets/home-server.env must be a host name with no scheme (no https://)" ;;
  esac
  for name in HC_PGVERIFY HC_PGVERIFY_DEPLOY PGVERIFY_REPO_BUCKET PGVERIFY_REPO_ENDPOINT PGVERIFY_REPO_REGION \
    PGVERIFY_REPO_PATH PGVERIFY_REPO_KEY PGVERIFY_REPO_KEY_SECRET PGVERIFY_CIPHER_PASS PGVERIFY_DUMP_BUCKET \
    PGVERIFY_DUMP_REGION PGVERIFY_DUMP_ENDPOINT PGVERIFY_DUMP_KEY PGVERIFY_DUMP_KEY_SECRET PGVERIFY_UPLOAD_ENABLED; do
    [[ "${!name:-}" =~ ^[A-Za-z0-9._:/@+=,-]*$ ]] ||
      die "$name in secrets/home-server.env has a character that is not safe in the VM's env file (letters, digits and . _ : / @ + = , - only)"
  done
}

# env_when_tunnel_on <1|0> <value>: the value while the role's tunnel is on, blank while it is off. A copy
# with its tunnel off is a standby: it takes no traffic, so it must send no pings (they would hide an outage
# of the live copy) and publish nothing; blank is how the guest scripts are told to do neither.
env_when_tunnel_on() { [ "$1" = 1 ] && printf '%s' "$2"; true; }

# render_vm_env <role> <out>: the VM's /etc/the-greatest/home-server.env. Each
# VM gets only its own token and check URLs; the trainer's R2 values go to ol alone,
# and pgverify's repo, cipher and dump-bucket values go to pgverify alone.
render_vm_env() {
  local role=$1 out=$2 tunnel=0
  role_tunnel_on "$role" && tunnel=1
  case "$role" in
    ol) printf '%s\n' "ROLE=ol" "REPO_REF=$REPO_REF" "TUNNELS_ENABLED=$tunnel" \
          "TUNNEL_TOKEN=${OL_TUNNEL_TOKEN:-}" "HC_HEARTBEAT=$(env_when_tunnel_on "$tunnel" "${HC_OL_HEARTBEAT:-}")" \
          "HC_DEPLOY=$(env_when_tunnel_on "$tunnel" "${HC_OL_DEPLOY:-}")" "HC_REFRESH=$(env_when_tunnel_on "$tunnel" "${HC_OL_REFRESH:-}")" \
          "HC_RECOMMENDER=$(env_when_tunnel_on "$tunnel" "${HC_RECOMMENDER:-}")" \
          "RECOMMENDATIONS_R2_ENDPOINT=$(env_when_tunnel_on "$tunnel" "${RECOMMENDATIONS_R2_ENDPOINT:-}")" \
          "RECOMMENDATIONS_R2_ACCESS_KEY=$(env_when_tunnel_on "$tunnel" "${RECOMMENDATIONS_R2_ACCESS_KEY:-}")" \
          "RECOMMENDATIONS_R2_SECRET_KEY=$(env_when_tunnel_on "$tunnel" "${RECOMMENDATIONS_R2_SECRET_KEY:-}")" \
          "RECOMMENDATIONS_R2_BUCKET=$(env_when_tunnel_on "$tunnel" "${RECOMMENDATIONS_R2_BUCKET:-}")" ;;
    fetcher) printf '%s\n' "ROLE=fetcher" "REPO_REF=$REPO_REF" "TUNNELS_ENABLED=$tunnel" \
          "TUNNEL_TOKEN=${FETCHER_TUNNEL_TOKEN:-}" "HC_HEARTBEAT=$(env_when_tunnel_on "$tunnel" "${HC_FETCHER_HEARTBEAT:-}")" \
          "HC_DEPLOY=$(env_when_tunnel_on "$tunnel" "${HC_FETCHER_DEPLOY:-}")" "HC_REFRESH=" ;;
    worldcat) printf '%s\n' "ROLE=worldcat" "REPO_REF=$REPO_REF" "TUNNELS_ENABLED=$tunnel" \
          "TUNNEL_TOKEN=${WORLDCAT_TUNNEL_TOKEN:-}" "HC_HEARTBEAT=$(env_when_tunnel_on "$tunnel" "${HC_WORLDCAT_HEARTBEAT:-}")" \
          "HC_DEPLOY=$(env_when_tunnel_on "$tunnel" "${HC_WORLDCAT_DEPLOY:-}")" "HC_REFRESH=" ;;
    wikidata) printf '%s\n' "ROLE=wikidata" "REPO_REF=$REPO_REF" "TUNNELS_ENABLED=$tunnel" \
          "TUNNEL_TOKEN=${WIKIDATA_TUNNEL_TOKEN:-}" "HC_HEARTBEAT=$(env_when_tunnel_on "$tunnel" "${HC_WIKIDATA_HEARTBEAT:-}")" \
          "HC_DEPLOY=$(env_when_tunnel_on "$tunnel" "${HC_WIKIDATA_DEPLOY:-}")" "HC_REFRESH=$(env_when_tunnel_on "$tunnel" "${HC_WIKIDATA_REFRESH:-}")" ;;
    # No tunnel and no heartbeat: it runs no always-on service. pg-restore-verified is its alert.
    pgverify)
      pgverify_env_check
      printf '%s\n' "ROLE=pgverify" "REPO_REF=$REPO_REF" "TUNNELS_ENABLED=0" "TUNNEL_TOKEN=" "HC_HEARTBEAT=" \
        "HC_DEPLOY=${HC_PGVERIFY_DEPLOY:-}" "HC_REFRESH=" "HC_PGVERIFY=${HC_PGVERIFY:-}" \
        "PGVERIFY_REPO_BUCKET=${PGVERIFY_REPO_BUCKET:-}" "PGVERIFY_REPO_ENDPOINT=${PGVERIFY_REPO_ENDPOINT:-}" \
        "PGVERIFY_REPO_REGION=${PGVERIFY_REPO_REGION:-}" "PGVERIFY_REPO_PATH=${PGVERIFY_REPO_PATH:-}" \
        "PGVERIFY_REPO_KEY=${PGVERIFY_REPO_KEY:-}" "PGVERIFY_REPO_KEY_SECRET=${PGVERIFY_REPO_KEY_SECRET:-}" \
        "PGVERIFY_CIPHER_PASS=${PGVERIFY_CIPHER_PASS:-}" "PGVERIFY_DUMP_BUCKET=${PGVERIFY_DUMP_BUCKET:-}" \
        "PGVERIFY_DUMP_REGION=${PGVERIFY_DUMP_REGION:-}" "PGVERIFY_DUMP_ENDPOINT=${PGVERIFY_DUMP_ENDPOINT:-}" \
        "PGVERIFY_DUMP_KEY=${PGVERIFY_DUMP_KEY:-}" "PGVERIFY_DUMP_KEY_SECRET=${PGVERIFY_DUMP_KEY_SECRET:-}" \
        "PGVERIFY_UPLOAD_ENABLED=${PGVERIFY_UPLOAD_ENABLED:-0}" ;;
    *) die "unknown VM role '$role'" ;;
  esac >"$out"
}

# render_user_data <role> <env-file> <out>
render_user_data() {
  vm_spec "$1"
  [ -f "$SSH_PUBKEY_FILE" ] || die "missing $SSH_PUBKEY_FILE"
  # The key goes into a single-quoted YAML scalar, so a comment containing " #" stays text.
  local key; key="$(cat "$SSH_PUBKEY_FILE")"
  # shellcheck disable=SC2016 # envsubst takes the variable list literally
  VM_NAME="$NAME" ROLE="$1" SSH_PUBKEY="${key//\'/\'\'}" ENV_B64="$(base64 -w0 <"$2")" \
    REPO_REF="$REPO_REF" envsubst '${VM_NAME} ${ROLE} ${SSH_PUBKEY} ${ENV_B64} ${REPO_REF}' \
    <"$HS_DIR/cloud-init/user-data.yaml.tmpl" >"$3"
}

VM_SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=no
  -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR)

# vm_ip <role>: the vmbr1 VMs' are fixed; ol's, worldcat's and wikidata's come from the guest agent.
vm_ip() {
  vm_spec "$1"
  case "$1" in fetcher) echo 10.20.0.10; return ;; pgverify) echo 10.20.0.20; return ;; esac
  on_host "qm guest cmd $VMID network-get-interfaces 2>/dev/null" |
    jq -r '[.[] | select(.name | test("^(eth|en)")) |."ip-addresses"[]? | select(."ip-address-type" == "ipv4") | ."ip-address"] | first // empty'
}

# vm_ssh <role> <cmd>: as `debian`, jumping through the host. Host keys are
# not pinned: the VMs are only reachable through the (pinned) host, and a
# rebuilt VM gets new keys by design.
vm_ssh() {
  local role=$1 ip; shift
  # vm_ip's ssh to the host would otherwise read the caller's stdin, and the
  # file meant for the VM (push_vm_env) would arrive empty.
  ip="$(vm_ip "$role" </dev/null)"
  [ -n "$ip" ] || die "no IPv4 address for $role yet"
  ssh "${VM_SSH_OPTS[@]}" -o ProxyCommand="ssh ${SSH_OPTS[*]} -W %h:%p root@$PVE_HOST" "debian@$ip" "$@"
}

# ensure_image [refresh]: the Debian cloud image, checksum-verified. A rebuild
# refreshes it; otherwise an existing copy is reused.
ensure_image() {
  local refresh=0 script
  if [ "${1:-}" = refresh ]; then refresh=1; fi
  # Downloads land in a staging dir under their real names, are verified there,
  # and only then replace the installed pair. A failure leaves the installed
  # image untouched. The reuse path re-verifies it against the stored SHA512SUMS.
  read -r -d '' script <<EOF || true
set -u
img=$DEBIAN_IMAGE
url=$DEBIAN_IMAGE_DIR
dir=/var/lib/vz/import
if [ '$(image_storage)' != local ]; then dir=\$(dirname "\$(pvesm path '$(image_storage):import/$DEBIAN_IMAGE')") || exit 1; fi
stage=\$(dirname \$dir)/.image-staging
mkdir -p \$dir
if [ $refresh = 0 ] && cd \$dir && [ -f \$img ] && [ -f SHA512SUMS ] && sha512sum --ignore-missing -c SHA512SUMS; then
  echo "reusing the verified local \$img" >&2
  exit 0
fi
rm -rf \$stage && mkdir -p \$stage && cd \$stage &&
  curl -fsSL -o \$img \$url/\$img && curl -fsSL -o SHA512SUMS \$url/SHA512SUMS &&
  sha512sum --ignore-missing -c SHA512SUMS &&
  mv \$img \$dir/\$img.new && mv SHA512SUMS \$dir/SHA512SUMS.new &&
  mv \$dir/\$img.new \$dir/\$img && mv \$dir/SHA512SUMS.new \$dir/SHA512SUMS
rc=\$?
cd / && rm -rf \$stage
exit \$rc
EOF
  on_host "$script" || die "could not fetch and verify $DEBIAN_IMAGE (any previous good copy is untouched)"
}

# render_meta_data <role> <out>: a fixed instance-id. Proxmox otherwise derives
# it from a hash of the cloud-init files, so every env change made the next
# boot a "new instance" and re-ran first boot over the running VM.
render_meta_data() {
  vm_spec "$1"
  printf 'instance-id: the-greatest-%s\nlocal-hostname: %s\n' "$NAME" "$NAME" >"$2"
}

cicustom() { echo "user=local:snippets/$NAME-user-data.yaml,meta=local:snippets/$NAME-meta-data.yaml"; }

write_snippet() { # write_snippet <role>; leaves the rendered env in $ENV_RENDERED
  local tmp; new_tmpdir tmp
  render_vm_env "$1" "$tmp/env"
  render_user_data "$1" "$tmp/env" "$tmp/user-data"
  render_meta_data "$1" "$tmp/meta-data"
  put_host "$tmp/user-data" "/var/lib/vz/snippets/$NAME-user-data.yaml" 0600
  put_host "$tmp/meta-data" "/var/lib/vz/snippets/$NAME-meta-data.yaml" 0600
  ENV_RENDERED="$tmp/env"
}

attach_os_disk() {
  on_host "qm set $VMID --scsi0 $(vm_storage):0,import-from=$(image_storage):import/$DEBIAN_IMAGE,discard=on,ssd=1,iothread=1 --boot order=scsi0 >/dev/null &&
    qm disk resize $VMID scsi0 ${OSDISK}G"
}

# create_vm: a VM provision creates always starts with its tunnel off and silent (ensure_vm clears any
# leftover flag first), so a re-created VM needs `provision --host <name> --enable-tunnels <role>` once it
# has been checked.
create_vm() {
  log "creating VM $VMID ($NAME)"
  on_host "qm create $VMID --name $NAME --machine q35 --cpu host --cores $CORES --memory $MEM --balloon 0 \
    --scsihw virtio-scsi-single --net0 $NET --agent enabled=1 --onboot 1 --startup $STARTUP \
    --ostype l26 --serial0 socket --vga serial0 --ide2 $(vm_storage):cloudinit \
    --ipconfig0 $IPCONFIG --cicustom $(cicustom)" || die "qm create $VMID failed"
  local half="VM $VMID ($NAME) was created but not finished and is left as it is; destroying it (qm destroy $VMID --purge) and re-running provision is Shane's call; a re-created VM starts with its tunnel off, so run provision --host ${HOST_NAME:-<name>} --enable-tunnels $NAME once it has been checked"
  if [ -n "$NAMESERVER" ]; then on_host "qm set $VMID --nameserver '$NAMESERVER' >/dev/null" || die "$half"; fi
  attach_os_disk || die "$half"
  if [ "$DATADISK" != 0 ]; then
    on_host "qm set $VMID --scsi1 $(data_storage):$DATADISK,discard=on,ssd=1,iothread=1 >/dev/null" || die "$half"
  fi
  on_host "qm start $VMID" || die "$half"
  note_change "created VM $VMID ($NAME)"
}

wait_for_first_boot() { # wait_for_first_boot <role>
  local i
  for i in $(seq 1 60); do (vm_ssh "$1" true) 2>/dev/null && break; sleep 10; done
  vm_ssh "$1" true || die "$1 never answered SSH"
  log "waiting for $1's cloud-init (the first image build takes several minutes)"
  local out
  out="$(vm_ssh "$1" "cloud-init status --wait >/dev/null; cloud-init status --long")" || true
  printf '%s\n' "$out" >&2
  grep -q 'status: done' <<<"$out" ||
    die "$1's cloud-init did not finish cleanly; read: vm_ssh $1 'sudo cat /var/log/cloud-init-output.log'"
}

converge_vm_settings() {
  local cfg drift=0
  cfg="$(on_host "qm config $VMID")"
  grep -qx "cores: $CORES" <<<"$cfg" || drift=1
  grep -qx "memory: $MEM" <<<"$cfg" || drift=1
  grep -qx "balloon: 0" <<<"$cfg" || drift=1
  grep -qx "onboot: 1" <<<"$cfg" || drift=1
  grep -qx "startup: $STARTUP" <<<"$cfg" || drift=1
  if [ "$DATADISK" != 0 ]; then
    grep -q '^scsi1:' <<<"$cfg" || die "VM $VMID ($NAME) has no data disk (scsi1); not touching it, look at: qm config $VMID"
  fi
  if [ "$drift" = 1 ]; then
    on_host "qm set $VMID --cores $CORES --memory $MEM --balloon 0 --onboot 1 --startup $STARTUP >/dev/null"
    note_change "VM $VMID settings (takes effect at its next restart)"
  fi
  # A VM created before the instance-id was pinned sees the change at its next
  # boot as one last new instance; the user-data's runcmd is safe to repeat.
  if ! grep -qx "cicustom: $(cicustom)" <<<"$cfg"; then
    on_host "qm set $VMID --cicustom $(cicustom) >/dev/null"
    note_change "VM $VMID cloud-init meta-data (fixed instance-id)"
  fi
}

push_vm_env() { # push_vm_env <role>: the env file, then a forced deploy if it changed
  local want have
  want="$(sha256sum <"$ENV_RENDERED" | cut -d' ' -f1)"
  have="$(vm_ssh "$1" "sudo sha256sum /etc/the-greatest/home-server.env | cut -d' ' -f1")"
  [ "$want" = "$have" ] && return 0
  vm_ssh "$1" "sudo install -m 0600 /dev/stdin /etc/the-greatest/home-server.env" <"$ENV_RENDERED"
  have="$(vm_ssh "$1" "sudo sha256sum /etc/the-greatest/home-server.env | cut -d' ' -f1")"
  [ "$want" = "$have" ] || die "the env file on $1 does not match what was sent; not deploying"
  vm_ssh "$1" "sudo touch /var/lib/the-greatest/force-deploy && sudo systemctl start the-greatest-deploy.service" ||
    log "deploy on $1 failed or was deferred; it retries every 15 minutes"
  note_change "$1 env"
}

# vm_exists <vmid>: exit 0 when the host lists the VM, 1 when it does not. A listing that fails (SSH, the
# cluster filesystem) dies: reading that as "absent" would clear a live VM's tunnel flag.
vm_exists() {
  local out
  out="$(on_host "qm list")" || die "could not list the host's VMs; not assuming VM $1 is absent"
  awk -v id="$1" '$1 == id {found = 1} END {exit !found}' <<<"$out"
}

# tunnel_roles_on_without <role>: TUNNEL_ROLES_ON with that one role left out (exact word match).
tunnel_roles_on_without() {
  local role out=""
  for role in ${TUNNEL_ROLES_ON:-}; do
    [ "$role" = "$1" ] || out="${out:+$out }$role"
  done
  printf '%s' "$out"
}

# clear_leftover_tunnel_flag <role>: a tunnel-enabled.<role> file left from an earlier move, or from
# --enable-tunnels run before the VM existed, would bring a new VM up with its tunnel on and live ping URLs
# and keys before anyone has checked it. Called for an absent VM only, before its snippet is rendered.
clear_leftover_tunnel_flag() {
  role_tunnel_on "$1" || return 0
  on_host "rm -f $HOST_STATE/tunnel-enabled.$1" || die "could not remove $HOST_STATE/tunnel-enabled.$1 on the host; no VM was created"
  TUNNEL_ROLES_ON="$(tunnel_roles_on_without "$1")"
  log "$1 has no VM yet but its tunnel was marked on"
  note_change "cleared a leftover tunnel-enabled.$1: a new VM starts with its tunnel off"
}

ensure_vm() {
  vm_spec "$1"
  ensure_image
  if ! vm_exists "$VMID"; then
    # Cleared before write_snippet: the snippet carries the env file, and a flag still set would put
    # TUNNELS_ENABLED=1 and live ping URLs into the new VM's user-data.
    clear_leftover_tunnel_flag "$1"
    write_snippet "$1"
    create_vm
    wait_for_first_boot "$1"
    return
  fi
  write_snippet "$1"
  converge_vm_settings
  if ! on_host "qm status $VMID | grep -q running"; then on_host "qm start $VMID"; note_change "started VM $VMID"; fi
  # push_vm_env needs the env file and state dir cloud-init creates, so a VM
  # still in its first boot is waited for. A finished VM answers at once.
  local ci
  ci="$( (vm_ssh "$1" 'cloud-init status') 2>/dev/null)" || true
  if ! grep -q 'status: done' <<<"$ci"; then wait_for_first_boot "$1"; fi
  push_vm_env "$1"
}

rebuild_vm() { # replace only the OS disk; the data disk is never touched (spec §5)
  host_has_role "$1" || die "$1 is not one of ${HOST_NAME:-}'s roles"
  vm_spec "$1"
  on_host "qm status $VMID >/dev/null 2>&1" || die "VM $VMID does not exist; run provision without --rebuild"
  ensure_image refresh
  write_snippet "$1"
  on_host "qm shutdown $VMID --timeout 120 || qm stop $VMID"
  on_host "qm disk unlink $VMID --idlist scsi0 --force" || die "could not unlink VM $VMID's OS disk; nothing was changed after the shutdown"
  local gone="VM $VMID now has no OS disk; re-run: provision --rebuild $1"
  attach_os_disk || die "$gone"
  on_host "qm cloudinit update $VMID" || die "$gone"
  on_host "qm start $VMID" || die "$gone"
  note_change "rebuilt VM $VMID ($NAME)"
  wait_for_first_boot "$1"
}

# switch_roles <role>: the roles to act on, one per line: that role, or every tunnel role of the host.
# Dies for a role the host does not have, and for pgverify, which never has a tunnel.
switch_roles() {
  if [ -z "${1:-}" ]; then tunnel_roles; return 0; fi
  host_has_role "$1" || die "$1 is not one of ${HOST_NAME:-}'s roles"
  [ "$1" != pgverify ] || die "pgverify has no tunnel"
  echo "$1"
}

# apply_tunnel_state <role>...: send each role its rendered env, which carries the new switch.
apply_tunnel_state() {
  local role
  for role in "$@"; do vm_spec "$role"; write_snippet "$role"; push_vm_env "$role"; done
}

# enable_tunnels [role]: turn the tunnel on for that role, or for every tunnel role of the host. Every
# check runs before any state changes, so a refusal leaves the host as it was.
enable_tunnels() {
  local roles role var files=""
  roles="$(switch_roles "${1:-}")" || exit 1
  for role in $roles; do
    var="${role^^}_TUNNEL_TOKEN"
    [ -n "${!var:-}" ] || die "$role has no tunnel token: set $var in secrets/home-server.env first (sops secrets/home-server.env)"
  done
  for role in $roles; do files="$files $HOST_STATE/tunnel-enabled.$role"; done
  if [ -n "$files" ]; then on_host "touch$files"; fi
  for role in $roles; do role_tunnel_on "$role" || TUNNEL_ROLES_ON="${TUNNEL_ROLES_ON:+$TUNNEL_ROLES_ON }$role"; done
  # shellcheck disable=SC2086 # one word per role
  apply_tunnel_state $roles
}

# disable_tunnels [role]: turn the tunnel off for that role, or for every tunnel role of the host; the
# forced deploy that follows stops and removes cloudflared (guest/deploy.sh).
disable_tunnels() {
  local roles role files=""
  roles="$(switch_roles "${1:-}")" || exit 1
  for role in $roles; do files="$files $HOST_STATE/tunnel-enabled.$role"; done
  if [ -n "$files" ]; then on_host "rm -f$files"; fi
  for role in $roles; do TUNNEL_ROLES_ON="$(tunnel_roles_on_without "$role")"; done
  # shellcheck disable=SC2086 # one word per role
  apply_tunnel_state $roles
}
