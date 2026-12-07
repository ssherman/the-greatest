# deployment/home-server/lib/hosts.sh
# shellcheck shell=bash
# shellcheck disable=SC2034 # the lists below are read by provision and the other libs
# Which host provision is managing: its committed settings (hosts/<name>.env)
# and its secrets (the per-host keys in secrets/home-server.env).

KNOWN_ROLES=(fetcher ol worldcat wikidata pgverify)
KNOWN_QUIRKS=(nic_offload_off thunderbolt_blacklist)
# Secret keys that differ per host. In the secrets file each carries a
# _<HOST> suffix; select_host_secrets maps the chosen host's back to the bare name.
PER_HOST_KEYS=(PVE_HOST PVE_LAN_IPV4 PVE_LAN_GATEWAY4 PVE_LAN_DNS VM_STORAGE DATA_STORAGE IMAGE_STORAGE ARC_MAX_BYTES HC_NIC_WATCHDOG)

# valid_host_name <name>: a name safe to put in a path and a variable suffix.
valid_host_name() { [[ "$1" =~ ^[a-z][a-z0-9-]*$ ]]; }

# _in_list <word> <list...>: true when the word is one of the list.
_in_list() {
  local w=$1 x; shift
  for x in "$@"; do [ "$x" = "$w" ] && return 0; done
  return 1
}

# load_host <name>: hosts/<name>.env -> HOST_* variables. Parsed, not sourced,
# like load_secrets: a value is data, never shell. Anything unexpected dies,
# naming the file, so a typo cannot quietly drop a role or a quirk.
load_host() {
  local name=$1 file line key value item role seen=" " var
  valid_host_name "$name" || die "invalid host name '$name' (lower-case letters, digits and - only)"
  # A size left exported in the operator's shell must not resize a VM: only the file sets them.
  for var in $(compgen -A variable | grep -E '^HOST_.*_(CORES|MEM)$' || true); do unset "$var"; done
  file="$HS_DIR/hosts/$name.env"
  [ -f "$file" ] || die "no such host: missing $file"
  local roles="" quirks="" log_only=0
  local -a sizes=() words=()
  while IFS= read -r line || [ -n "$line" ]; do
    [[ -z "$line" || "$line" == \#* ]] && continue
    [[ "$line" == *=* ]] || die "$file: not a KEY=value line: $line"
    key="${line%%=*}" value="${line#*=}"
    # A key written twice would silently let the last line replace the first.
    [[ "$seen" != *" $key "* ]] || die "$file: $key is set twice"
    seen+="$key "
    case "$key" in
      ROLES)
        # read -ra splits on whitespace without globbing, and the list is rebuilt
        # with single spaces, which is what host_has_role matches against.
        read -ra words <<<"$value"
        roles=""
        for item in ${words[@]+"${words[@]}"}; do
          _in_list "$item" "${KNOWN_ROLES[@]}" || die "$file: unknown role '$item'"
          roles+="${roles:+ }$item"
        done ;;
      QUIRKS)
        read -ra words <<<"$value"
        quirks=""
        for item in ${words[@]+"${words[@]}"}; do
          _in_list "$item" "${KNOWN_QUIRKS[@]}" || die "$file: unknown quirk '$item'"
          quirks+="${quirks:+ }$item"
        done ;;
      NIC_WATCHDOG_LOG_ONLY)
        [[ "$value" == 0 || "$value" == 1 ]] || die "$file: NIC_WATCHDOG_LOG_ONLY must be 0 or 1"
        log_only="$value" ;;
      *_CORES | *_MEM)
        # The role is written in upper case (FETCHER_CORES): a lower-case one would export a name nothing reads.
        role="${key%_*}"
        role="${role,,}"
        [[ "${key%_*}" == "${role^^}" ]] || die "$file: unknown setting '$key'"
        _in_list "$role" "${KNOWN_ROLES[@]}" || die "$file: unknown setting '$key'"
        [[ "$value" =~ ^[0-9]+$ ]] || die "$file: $key must be digits"
        sizes+=("HOST_$key=$value") ;;
      *) die "$file: unknown setting '$key'" ;;
    esac
  done <"$file"
  export HOST_NAME="$name" HOST_ROLES="$roles" HOST_QUIRKS="$quirks" HOST_NIC_WATCHDOG_LOG_ONLY="$log_only"
  if [ "${#sizes[@]}" -gt 0 ]; then
    for item in "${sizes[@]}"; do export "${item?}"; done
  fi
}

# select_host_secrets: after load_secrets, expose the selected host's
# <KEY>_<HOST> values under the bare names the rest of provision reads. A bare
# key still in the secrets file is an error, never a fallback: it would
# silently point one host at the other's address.
select_host_secrets() {
  local suffix key suffixed
  suffix="${HOST_NAME^^}"
  suffix="${suffix//-/_}"
  for key in "${PER_HOST_KEYS[@]}"; do
    [ -z "${!key:-}" ] || die "rename $key to ${key}_$suffix in secrets/home-server.env (or unset it in your shell)"
    suffixed="${key}_$suffix"
    if [ -n "${!suffixed:-}" ]; then export "$key=${!suffixed}"; else unset "$key"; fi
  done
  [ -n "${PVE_HOST:-}" ] || die "PVE_HOST_$suffix is not set in secrets/home-server.env"
}

# The lists are space-separated words; a missing one (no host loaded) is empty.
host_has_role() { [[ " ${HOST_ROLES:-} " == *" $1 "* ]]; }
host_has_quirk() { [[ " ${HOST_QUIRKS:-} " == *" $1 "* ]]; }
