#!/usr/bin/env bash
# shellcheck disable=SC2016  # stub bodies are single-quoted on purpose
# deployment/home-server/test/hosts_test.sh
# Host selection: the committed hosts/*.env files, how they are parsed, and the
# per-host secret keys. Nothing here reaches a host: sops and ssh are stubs.
set -uo pipefail
# shellcheck source=helpers.sh
. "$(dirname "$0")/helpers.sh"
# shellcheck source=../lib/common.sh
. "$HS_DIR/lib/common.sh"
# shellcheck source=../lib/hosts.sh
. "$HS_DIR/lib/hosts.sh"
# shellcheck source=../lib/vm.sh
. "$HS_DIR/lib/vm.sh"

# HS_DIR is overridden in subshells below, so the real one is kept under another name.
REAL_HS="$HS_DIR"

# host_file <name> <body>: a sandbox HS_DIR holding hosts/<name>.env
host_file() { new_sandbox; mkdir -p "$SANDBOX/hosts"; printf '%s' "$2" >"$SANDBOX/hosts/$1.env"; }
loaded() { (HS_DIR="$SANDBOX"; load_host "$1" && env); }

t_load_host_reads_settings() {
  host_file x $'# c\nROLES=fetcher ol\nQUIRKS=thunderbolt_blacklist\nNIC_WATCHDOG_LOG_ONLY=1\nFETCHER_CORES=8\nFETCHER_MEM=16384\n'
  local out; out="$(loaded x)" || return 1
  for line in HOST_NAME=x 'HOST_ROLES=fetcher ol' HOST_QUIRKS=thunderbolt_blacklist HOST_NIC_WATCHDOG_LOG_ONLY=1 \
    HOST_FETCHER_CORES=8 HOST_FETCHER_MEM=16384; do grep -qxF -- "$line" <<<"$out" || return 1; done
}
t_load_host_empty_roles() {
  host_file x $'ROLES=\n'
  local out; out="$(loaded x)" || return 1
  grep -qx 'HOST_ROLES=' <<<"$out" && grep -qx 'HOST_NIC_WATCHDOG_LOG_ONLY=0' <<<"$out" && grep -qx 'HOST_QUIRKS=' <<<"$out"
}
t_load_host_rejects() {
  local body
  host_file x $'ROLES=ol\n'; (HS_DIR="$SANDBOX"; load_host nope) 2>/dev/null && return 1
  # The file exists, so ../x can only fail on its name.
  printf 'ROLES=ol\n' >"$SANDBOX/x.env"
  (HS_DIR="$SANDBOX"; load_host ../x) 2>/dev/null && return 1
  for body in $'PVE_HOST=pve\n' $'ROLES=ol nope\n' $'QUIRKS=nope\n' $'FETCHER_MEM=16g\n' $'NOPE_CORES=2\n' \
    $'NIC_WATCHDOG_LOG_ONLY=yes\n' $'ROLES=$(id)\n'; do
    host_file x "$body"; (HS_DIR="$SANDBOX"; load_host x) 2>/dev/null && return 1
  done
  return 0
}
# A glob in a value is data: it must not match files in the working directory.
t_load_host_glob_is_data() {
  host_file x $'ROLES=f*\n'
  : >"$SANDBOX/fetcher"
  (cd "$SANDBOX" && HS_DIR="$SANDBOX" && load_host x) 2>/dev/null && return 1
  host_file x $'QUIRKS=nic_*\n'
  : >"$SANDBOX/nic_offload_off"
  (cd "$SANDBOX" && HS_DIR="$SANDBOX" && load_host x) 2>/dev/null && return 1
  return 0
}
# Tabs and repeated spaces between words are normalised to single spaces.
t_load_host_normalises_whitespace() {
  host_file x $'ROLES=fetcher\t ol\nQUIRKS=nic_offload_off\tthunderbolt_blacklist\n'
  local out; out="$(loaded x)" || return 1
  grep -qxF 'HOST_ROLES=fetcher ol' <<<"$out" && grep -qxF 'HOST_QUIRKS=nic_offload_off thunderbolt_blacklist' <<<"$out" || return 1
  (HS_DIR="$SANDBOX"; load_host x; host_has_role fetcher && host_has_role ol && host_has_quirk thunderbolt_blacklist)
}
# A key written twice would let the last line silently replace the first.
t_load_host_rejects_a_repeated_key() {
  local out body
  for body in $'ROLES=ol\nROLES=fetcher\n' $'QUIRKS=\nQUIRKS=nic_offload_off\n' $'FETCHER_MEM=1\nFETCHER_MEM=2\n' \
    $'NIC_WATCHDOG_LOG_ONLY=0\nNIC_WATCHDOG_LOG_ONLY=1\n'; do
    host_file x "$body"
    out="$( (HS_DIR="$SANDBOX"; load_host x) 2>&1)" && return 1
    grep -q "x.env" <<<"$out" && grep -qE "(ROLES|QUIRKS|FETCHER_MEM|NIC_WATCHDOG_LOG_ONLY)" <<<"$out" || return 1
  done
  host_file x $'ROLES=ol\nROLES=fetcher\n'
  out="$( (HS_DIR="$SANDBOX"; load_host x) 2>&1)"
  grep -q 'ROLES' <<<"$out" && grep -qi 'twice\|repeated\|duplicate' <<<"$out"
}
# The role in a size key is upper case, as the committed files write it.
t_load_host_rejects_a_lower_case_size_key() {
  host_file x $'fetcher_CORES=4\n'
  ! (HS_DIR="$SANDBOX"; load_host x) 2>/dev/null &&
    [ -z "$( (HS_DIR="$SANDBOX"; load_host x; printenv HOST_fetcher_CORES) 2>/dev/null)" ]
}
# load_with_stale_sizes: load_host (call it in a subshell) after sizes were exported by the operator's shell.
load_with_stale_sizes() {
  export HOST_FETCHER_CORES=64 HOST_OL_CORES=64 HOST_OL_MEM=999999
  HS_DIR="$SANDBOX"
  load_host x && env
}
# A size exported in the operator's shell must not resize a VM the file does not size.
t_load_host_ignores_stale_sizes_in_the_environment() {
  host_file x $'ROLES=ol\nOL_MEM=2048\n'
  local out
  out="$(load_with_stale_sizes)" || return 1
  grep -qx 'HOST_OL_MEM=2048' <<<"$out" && ! grep -q '^HOST_FETCHER_CORES=' <<<"$out" && ! grep -q '^HOST_OL_CORES=' <<<"$out"
}
picked() { (HOST_NAME="$1"; shift; for kv in "$@"; do export "${kv?}"; done; select_host_secrets && env); }
t_select_host_secrets_maps() {
  local out
  out="$(unset "${PER_HOST_KEYS[@]}"; picked ultra PVE_HOST_ULTRA=pve-u PVE_LAN_IPV4_ULTRA=192.0.2.9/24 \
    VM_STORAGE_ULTRA=local-zfs PVE_HOST_MINI=pve-m DATA_STORAGE_MINI=rpool2)" || return 1
  grep -qx 'PVE_HOST=pve-u' <<<"$out" && grep -qx 'PVE_LAN_IPV4=192.0.2.9/24' <<<"$out" &&
    grep -qx 'VM_STORAGE=local-zfs' <<<"$out" && ! grep -q '^DATA_STORAGE=' <<<"$out"
}
t_select_host_secrets_refuses_unsuffixed() {
  local out rc=0
  out="$( (unset "${PER_HOST_KEYS[@]}"; picked ultra PVE_HOST=pve-m PVE_HOST_ULTRA=pve-u) 2>&1)" || rc=$?
  [ "$rc" = 1 ] && grep -q 'rename PVE_HOST to PVE_HOST_ULTRA' <<<"$out" && grep -q '(or unset it in your shell)' <<<"$out"
}
t_select_host_secrets_requires_host() {
  local out rc=0
  out="$( (unset "${PER_HOST_KEYS[@]}"; picked ultra PVE_HOST_MINI=pve-m) 2>&1)" || rc=$?
  [ "$rc" = 1 ] && grep -q 'PVE_HOST_ULTRA is not set' <<<"$out"
}
# The real script: no --host, or an unknown one, dies before sops and ssh.
t_provision_requires_host() {
  new_sandbox; stub sops 'exit 1'; stub ssh 'exit 255'
  local out rc=0
  out="$("$REAL_HS/provision" --verify 2>&1)" || rc=$?
  [ "$rc" = 1 ] && grep -q 'needs --host' <<<"$out" && ! called '^sops' && ! called '^ssh' || return 1
  rc=0; out="$("$REAL_HS/provision" --host nope 2>&1)" || rc=$?
  [ "$rc" = 1 ] && grep -q "hosts/nope.env" <<<"$out" && ! called '^sops' && ! called '^ssh'
}
# provision_run <args>: the real script with sops and ssh stubbed; leaves its output in $PR_OUT, status in $PR_RC.
provision_run() {
  new_sandbox; stub sops 'exit 1'; stub ssh 'exit 255'
  PR_RC=0
  PR_OUT="$("$REAL_HS/provision" "$@" 2>&1)" || PR_RC=$?
}
# A role argument the host cannot act on dies before anything is decrypted or reached.
# These run the real script against the committed host files, so they name `worldcat`: the design keeps it
# on the Mini, and moving fetcher or ol between the hosts must not break them.
t_provision_refuses_a_foreign_role_early() {
  provision_run --host mini --rebuild nope
  [ "$PR_RC" = 1 ] && grep -q "nope is not one of mini's roles" <<<"$PR_OUT" && ! called '^sops' && ! called '^ssh' || return 1
  provision_run --host ultra --rebuild worldcat
  [ "$PR_RC" = 1 ] && grep -q "worldcat is not one of ultra's roles" <<<"$PR_OUT" && ! called '^sops' && ! called '^ssh'
}
t_provision_refuses_a_bad_tunnel_role_early() {
  local flag
  for flag in --enable-tunnels --disable-tunnels; do
    provision_run --host mini "$flag" nope
    [ "$PR_RC" = 1 ] && grep -q "nope is not one of mini's roles" <<<"$PR_OUT" && ! called '^sops' && ! called '^ssh' || return 1
    provision_run --host mini "$flag" pgverify
    [ "$PR_RC" = 1 ] && grep -q 'pgverify has no tunnel' <<<"$PR_OUT" && ! called '^sops' && ! called '^ssh' || return 1
  done
}
# A good role gets as far as sops, which fails here: the role was parsed and accepted.
t_provision_accepts_a_tunnel_role() {
  provision_run --host mini --enable-tunnels worldcat
  [ "$PR_RC" = 1 ] && grep -q 'could not decrypt' <<<"$PR_OUT" && called '^sops' && ! called '^ssh' || return 1
  provision_run --host mini --enable-tunnels --ref main
  [ "$PR_RC" = 1 ] && grep -q 'could not decrypt' <<<"$PR_OUT" && called '^sops' && ! called '^ssh'
}
# Parsing goes on after the role: a bad --ref after it is still caught.
t_provision_parses_on_after_the_role() {
  provision_run --host mini --disable-tunnels worldcat --ref "bad;ref"
  [ "$PR_RC" = 1 ] && grep -q 'invalid --ref' <<<"$PR_OUT" && ! called '^sops' && ! called '^ssh'
}
# The committed host files.
t_repo_hosts_load() { local f; for f in "$REAL_HS"/hosts/*.env; do (load_host "$(basename "$f" .env)") >/dev/null || return 1; done; }
t_each_role_on_one_host() {
  local role n
  for role in "${KNOWN_ROLES[@]}"; do
    n="$(for f in "$REAL_HS"/hosts/*.env; do (load_host "$(basename "$f" .env)"; host_has_role "$role" && echo x); done | wc -l)"
    [ "$n" = 1 ] || { echo "$role is on $n hosts"; return 1; }
  done
}
t_hosts_hold_no_addresses() { ! grep -qE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+|://|TOKEN' "$REAL_HS"/hosts/*.env; }

t_managed_roles_follow_host() {
  [ "$(HOST_ROLES='wikidata worldcat pgverify' PGVERIFY_ENABLED=0; managed_roles | xargs)" = 'wikidata worldcat' ] &&
    [ "$(HOST_ROLES='wikidata worldcat pgverify' PGVERIFY_ENABLED=1; managed_roles | xargs)" = 'wikidata worldcat pgverify' ] &&
    [ -z "$(HOST_ROLES=''; managed_roles)" ]
}
t_foreign_vmids_follow_host() {
  local out
  out="$(HOST_ROLES='worldcat wikidata pgverify'
    on_host() { printf '%s\n' ' VMID NAME STATUS' ' 101 mb running' ' 110 ol running' ' 120 fetcher running' \
      ' 130 worldcat running' ' 140 pgverify stopped' ' 150 wikidata running'; }
    running_foreign_vmids | xargs)"
  [ "$out" = '101 110 120' ]
}
t_vm_spec_overrides() {
  (export HOST_FETCHER_CORES=8 HOST_FETCHER_MEM=16384; vm_spec fetcher && [ "$CORES $MEM $VMID" = '8 16384 120' ] &&
    vm_spec ol && [ "$CORES $MEM" = '12 24576' ]) &&
    (unset HOST_FETCHER_CORES HOST_FETCHER_MEM; vm_spec fetcher && [ "$CORES $MEM" = '8 12288' ])
}
t_rebuild_refuses_other_hosts_role() {
  local out rc=0
  out="$( (HOST_NAME=ultra HOST_ROLES=ol; on_host() { echo "on_host $*"; }; rebuild_vm fetcher) 2>&1)" || rc=$?
  [ "$rc" = 1 ] && grep -q "fetcher is not one of ultra's roles" <<<"$out" && ! grep -q '^on_host' <<<"$out"
}
t_role_vmid_keeps_callers_spec() {
  (VMID=7 CORES=9; [ "$(role_vmid worldcat)" = 130 ] && [ "$VMID $CORES" = '7 9' ])
}

check "load_host exports roles, quirks, the log-only flag and size overrides" t_load_host_reads_settings
check "an empty ROLES loads, with the watchdog flag defaulting to 0" t_load_host_empty_roles
check "load_host refuses a missing file, a path name, unknown keys, roles, quirks and bad values" t_load_host_rejects
check "a glob in ROLES or QUIRKS is rejected, never expanded against the working directory" t_load_host_glob_is_data
check "tabs and extra spaces between roles and quirks are normalised to single spaces" t_load_host_normalises_whitespace
check "a key written twice in a host file is refused, naming the file and the key" t_load_host_rejects_a_repeated_key
check "a size key with a lower-case role is an unknown key" t_load_host_rejects_a_lower_case_size_key
check "load_host drops sizes left in the environment before it reads the file" t_load_host_ignores_stale_sizes_in_the_environment
check "provision refuses a role the host does not have before decrypting or reaching anything" t_provision_refuses_a_foreign_role_early
check "provision refuses a bad --enable-tunnels / --disable-tunnels role before decrypting or reaching anything" t_provision_refuses_a_bad_tunnel_role_early
check "a good tunnel role, or none, is parsed and gets as far as sops" t_provision_accepts_a_tunnel_role
check "argument parsing goes on after a tunnel role" t_provision_parses_on_after_the_role
check "select_host_secrets maps suffixed keys to bare ones and leaves unset ones unset" t_select_host_secrets_maps
check "select_host_secrets refuses an unsuffixed per-host key" t_select_host_secrets_refuses_unsuffixed
check "select_host_secrets dies when the host's PVE_HOST is missing" t_select_host_secrets_requires_host
check "provision without --host, or with an unknown one, dies before sops and ssh" t_provision_requires_host
check "every committed host file loads" t_repo_hosts_load
check "each role is listed on exactly one committed host" t_each_role_on_one_host
check "committed host files hold no addresses, URLs or tokens" t_hosts_hold_no_addresses
check "managed_roles lists the host's roles, with pgverify only when enabled" t_managed_roles_follow_host
check "running_foreign_vmids skips every VMID of the host's roles" t_foreign_vmids_follow_host
check "vm_spec takes per-host core and memory overrides and leaves the rest alone" t_vm_spec_overrides
check "rebuild_vm refuses a role the host does not have, before touching the host" t_rebuild_refuses_other_hosts_role
check "role_vmid prints the VMID without disturbing the caller's spec variables" t_role_vmid_keeps_callers_spec
finish
