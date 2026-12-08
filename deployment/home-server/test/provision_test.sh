#!/usr/bin/env bash
# shellcheck disable=SC2016  # stub bodies and bash -c programs are single-quoted on purpose
# deployment/home-server/test/provision_test.sh
# provision's own plumbing: reading the secrets, the --ref check, put_host's
# file mode, the house's public IPv4, and --recovery's guest re-check. Nothing
# here reaches a host: on_host, sops and ssh are function overrides or stubs.
set -uo pipefail
# shellcheck source=helpers.sh
. "$(dirname "$0")/helpers.sh"
# shellcheck source=../lib/common.sh
. "$HS_DIR/lib/common.sh"
# shellcheck source=../lib/hosts.sh
. "$HS_DIR/lib/hosts.sh"
# shellcheck source=../lib/host.sh
. "$HS_DIR/lib/host.sh"
# shellcheck source=../lib/vm.sh
. "$HS_DIR/lib/vm.sh"
# shellcheck source=../lib/verify.sh
. "$HS_DIR/lib/verify.sh"

# No host is loaded here, so the settings are those of `mini`'s shape (the one host there was before
# there were two): these tests are about what a host's roles and quirks do, not about which host has
# which. Tests of the other shape set their own values inside their own subshells.
HOST_ROLES='fetcher ol worldcat wikidata pgverify'
HOST_QUIRKS=nic_offload_off
HOST_NIC_WATCHDOG_LOG_ONLY=0

# ensure_env: the settings ensure_run's subshell needs. A function defined up here, so the later tests that
# set the same names in their own subshells do not read as a leak.
ensure_env() {
  export SSH_PUBKEY_FILE="$SANDBOX/key.pub" REPO_REF=main HOST_ROLES='ol fetcher' TUNNEL_ROLES_ON='ol fetcher'
  export FETCHER_TUNNEL_TOKEN=f-token HC_FETCHER_HEARTBEAT=https://hc.test/f-beat HC_FETCHER_DEPLOY=https://hc.test/f-deploy
}
# keep_ensure_results: what ensure_vm left behind, copied out of its subshell: the env it rendered, the
# tunnel roles still on, and the changes it recorded. (The rendered env is read by name: it is set in a
# library function.)
keep_ensure_results() {
  local v=ENV_RENDERED
  command -p cp "${!v}" "$SANDBOX/env"
  printf '%s\n' "$TUNNEL_ROLES_ON" >"$SANDBOX/roles"
  printf '%s\n' "${CHANGES[@]}" >"$SANDBOX/changes"
}

# secrets <plaintext>: load_secrets in a subshell, with sops replaced by a
# function printing <plaintext>; prints the resulting environment.
secrets() {
  (
    new_sandbox
    mkdir -p "$SANDBOX/secrets" && : >"$SANDBOX/secrets/home-server.env"
    REPO_ROOT="$SANDBOX"
    PLAIN="$1"
    sops() { printf '%s' "$PLAIN"; }
    unset PVE_HOST OL_TUNNEL_TOKEN FETCHER_TUNNEL_TOKEN HC_OL_DEPLOY lower
    load_secrets && env
  )
}
# secrets_has <plaintext> <exact line>: captured first, never piped. Under
# pipefail, `secrets | grep -q` fails when grep exits on its match while env
# is still writing (SIGPIPE), which a CI runner's large environment hits.
secrets_has() {
  local out
  out="$(secrets "$1")" || return 1
  grep -qxF -- "$2" <<<"$out"
}
t_single_trailing_equals() {
  secrets_has $'PVE_HOST=pve-test\nOL_TUNNEL_TOKEN=eyJhIjoiYiJ9=\n' 'OL_TUNNEL_TOKEN=eyJhIjoiYiJ9='
}
t_double_trailing_equals() {
  secrets_has $'PVE_HOST=pve-test\nFETCHER_TUNNEL_TOKEN=eyJh==\n' 'FETCHER_TUNNEL_TOKEN=eyJh=='
}
t_equals_in_middle() {
  secrets_has $'PVE_HOST=pve-test\nHC_OL_DEPLOY=https://hc.test/x?a=1&b=2\n' 'HC_OL_DEPLOY=https://hc.test/x?a=1&b=2'
}
t_last_line_without_newline() {
  secrets_has $'PVE_HOST=pve-test\nOL_TUNNEL_TOKEN=abc=' 'OL_TUNNEL_TOKEN=abc='
}
t_non_matching_lines_ignored() {
  local out
  out="$(secrets $'PVE_HOST=pve-test\n# COMMENT=1\nlower=x\nNO_EQUALS_SIGN\n')" || return 1
  grep -qx 'PVE_HOST=pve-test' <<<"$out" && ! grep -q '^lower=' <<<"$out" &&
    ! grep -q '^NO_EQUALS_SIGN' <<<"$out" && ! grep -q 'COMMENT' <<<"$out"
}
t_value_is_not_shell() {
  secrets_has $'PVE_HOST=pve-test\nOL_TUNNEL_TOKEN=$(touch /nonexistent/x) `id`\n' \
    'OL_TUNNEL_TOKEN=$(touch /nonexistent/x) `id`'
}
t_failing_sops_dies() {
  local out rc=0
  out="$( (
    new_sandbox
    mkdir -p "$SANDBOX/secrets" && : >"$SANDBOX/secrets/home-server.env"
    REPO_ROOT="$SANDBOX"
    sops() { return 1; }
    load_secrets
    echo "survived"
  ) 2>&1)" || rc=$?
  [ "$rc" = 1 ] && grep -q 'could not decrypt' <<<"$out" && ! grep -q survived <<<"$out"
}

t_valid_refs() {
  valid_ref main && valid_ref worktree-home-server && valid_ref release/2026.10_1 &&
    ! valid_ref "main'; rm -rf /" && ! valid_ref 'a b' && ! valid_ref '$(id)' &&
    ! valid_ref 'x:y' && ! valid_ref '--upload-pack=x' && ! valid_ref ''
}
# The real script: a bad --ref dies before it decrypts anything, a good one
# gets as far as sops (a stub that fails), so neither reaches a host.
t_provision_rejects_bad_ref() {
  new_sandbox
  stub sops 'exit 1'
  stub ssh 'exit 255'
  local out rc=0
  out="$("$HS_DIR/provision" --ref "main';touch x" 2>&1)" || rc=$?
  [ "$rc" = 1 ] && grep -q 'invalid --ref' <<<"$out" && ! called '^sops' && ! called '^ssh' || return 1
  : >"$CALLS"; rc=0
  out="$("$HS_DIR/provision" --host mini --ref main 2>&1)" || rc=$?
  [ "$rc" = 1 ] && grep -q 'could not decrypt' <<<"$out" && called '^sops' && ! called '^ssh'
}
t_host_state_rejects_bad_stored_ref() {
  local rc=0
  (
    on_host() { case "$*" in *repo-ref*) echo "main;id" ;; *) return 0 ;; esac; }
    load_host_state ""
  ) 2>/dev/null || rc=$?
  [ "$rc" = 1 ]
}

# put_host: the bytes are written under umask 077. on_host runs the command
# locally; `cat` records the mode of the file it is writing into (its fd 1) at
# the moment of writing, which is the window the umask closes.
t_put_host_mode() {
  if [ ! -d /proc/self/fd ]; then echo "SKIP  put_host mode: no /proc here"; return 0; fi
  new_sandbox
  local dest="$SANDBOX/etc/secret.env" src="$SANDBOX/src"
  printf 'TOKEN=x\n' >"$src"
  mkdir -p "$SANDBOX/etc"
  # A .new left behind world-readable by an earlier failed run.
  printf 'old\n' >"$dest.new" && command -p chmod 0644 "$dest.new"
  (
    on_host() {
      MODES="$SANDBOX/modes" bash -c '
        cat() { command -p stat -L -c %a "/proc/$BASHPID/fd/1" >>"$MODES"; command -p cat "$@"; }
        '"$*"
    }
    put_host "$src" "$dest" 0640
  ) >/dev/null 2>&1 || return 1
  [ "$(command -p cat "$SANDBOX/modes")" = 600 ] &&
    [ "$(command -p stat -c %a "$dest")" = 640 ] && [ "$(command -p cat "$dest")" = "TOKEN=x" ] &&
    [ ! -e "$dest.new" ]
}

t_house_ip_read() {
  [ "$(on_host() { printf 'fl=1\nip=203.0.113.7\nts=1\n'; }; house_public_ipv4)" = 203.0.113.7 ]
}
t_house_ip_unreadable_fails() {
  (on_host() { return 7; }; house_public_ipv4) && return 1
  (on_host() { printf 'ip=2001:db8::1\n'; }; house_public_ipv4) && return 1
  return 0
}
t_firewall_dies_without_house_ip() {
  local out rc=0
  out="$( (
    HOST_ROLES=fetcher LAN_IPV4_CIDR=192.0.2.0/24 LAN_IPV6_PREFIX=''
    on_host() { case "$*" in *cdn-cgi/trace*) return 7 ;; *) echo "on_host $*" ;; esac; }
    converge_host_firewall
  ) 2>&1)" || rc=$?
  [ "$rc" = 1 ] && grep -q "public IPv4" <<<"$out" && ! grep -q 'cat >' <<<"$out" &&
    ! grep -q 'confirm-or-revert' <<<"$out"
}
t_firewall_files_follow_roles() {
  [ "$(HOST_ROLES='ol fetcher'; firewall_pairs | xargs)" = \
    'host.fw:/etc/pve/local/host.fw 110.fw:/etc/pve/firewall/110.fw 120.fw:/etc/pve/firewall/120.fw cluster.fw:/etc/pve/firewall/cluster.fw' ] &&
    [ "$(HOST_ROLES=''; firewall_pairs | xargs)" = 'host.fw:/etc/pve/local/host.fw cluster.fw:/etc/pve/firewall/cluster.fw' ] &&
    ! (HOST_ROLES='worldcat wikidata pgverify'; firewall_pairs) | grep -q '120.fw'
}
# The write order is by VMID whatever order the roles file lists them in, so mini writes what it always did.
t_firewall_pairs_ascend_by_vmid() {
  [ "$(HOST_ROLES='fetcher ol worldcat wikidata pgverify'; firewall_pairs | xargs)" = \
    'host.fw:/etc/pve/local/host.fw 110.fw:/etc/pve/firewall/110.fw 120.fw:/etc/pve/firewall/120.fw 130.fw:/etc/pve/firewall/130.fw 140.fw:/etc/pve/firewall/140.fw 150.fw:/etc/pve/firewall/150.fw cluster.fw:/etc/pve/firewall/cluster.fw' ]
}
# No fetcher and no pgverify: nothing needs the house's address, so it is never asked for.
t_firewall_skips_house_ip_without_vmbr1_roles() {
  local out
  out="$( (HOST_ROLES=ol LAN_IPV4_CIDR=192.0.2.0/24 LAN_IPV6_PREFIX=''
    on_host() { case "$*" in *sha256sum*) echo x ;; *'pve-firewall status'*) echo 'Status: enabled/running' ;; *) echo "on_host $*" >&2 ;; esac; }
    sleep() { :; }; assert_nat_rules_single() { :; }
    converge_host_firewall) 2>&1)" || return 1
  ! grep -q 'cdn-cgi/trace' <<<"$out"
}
t_lan_control_role() {
  [ "$(HOST_ROLES='fetcher ol'; lan_control_role)" = ol ] && [ -z "$(HOST_ROLES=fetcher; lan_control_role)" ] &&
    [ "$(HOST_ROLES='wikidata worldcat pgverify'; lan_control_role)" = wikidata ]
}
t_verify_vms_skips_absent_roles() {
  local out
  # shellcheck disable=SC2317,SC2329 # called by verify_vms, which a no-roles host must not reach
  out="$(HOST_ROLES=''; on_host() { return 1; }; vm_ssh() { echo "vm_ssh $*"; return 1; }; verify_vms)"
  ! grep -q '^FAIL' <<<"$out" && ! grep -q '^vm_ssh' <<<"$out" && grep -q 'runs no managed VMs' <<<"$out"
}
# A fetcher with no LAN VM beside it: the host is the positive control, and no probe names ol.
t_egress_control_falls_back_to_host() {
  local out
  out="$(HOST_ROLES=fetcher
    tcp_from_vm() { echo "tcp_from_vm $*"; }; on_host() { echo "on_host $*"; }
    egress_control 192.0.2.1 53)"
  grep -q '^on_host .*/dev/tcp/192.0.2.1/53' <<<"$out" && ! grep -q 'tcp_from_vm' <<<"$out"
}

# --recovery: after the host reboot, the pre-existing guests are checked again.
t_recovery_rechecks_guests() {
  local out
  out="$(
    crash_service() { :; }
    vm_ssh() { return 1; }
    sleep() { :; }
    verify_host() { :; }
    verify_vms() { :; }
    verify_egress() { :; }
    on_host() { case "$*" in *"qm status 101"*) return 0 ;; *"qm status 102"*) return 1 ;; *) return 0 ;; esac; }
    verify_recovery "101 102" 2>/dev/null
  )"
  grep -qx 'PASS  pre-existing guest 101 still running after the reboot' <<<"$out" &&
    grep -q '^FAIL  pre-existing guest 102 still running after the reboot' <<<"$out"
}

# The VMs provision made (110, 120, 130) are never "foreign"; any other running guest is.
t_foreign_vmids_ignore_ours() {
  local out
  out="$(
    on_host() {
      printf '%s\n' '      VMID NAME   STATUS     MEM(MB)' '       110 ol     running    24576' \
        '       120 fetcher running    6144' '       130 worldcat running   4096' '       150 wikidata running  12288' \
        '       101 other  running    2048' '       102 off    stopped    1024'
    }
    running_foreign_vmids
  )"
  [ "$out" = 101 ]
}

# 140 is ours too (pgverify): never "foreign", so --verify does not treat it as a guest it must leave alone.
t_foreign_vmids_ignore_pgverify() {
  local out
  out="$(
    on_host() {
      printf '%s\n' '      VMID NAME   STATUS     MEM(MB)' '       110 ol     running    24576' \
        '       140 pgverify running   8192' '       101 other  running    2048'
    }
    running_foreign_vmids
  )"
  [ "$out" = 101 ]
}
# ol's address comes from an ssh to the host; that ssh must not eat the stdin
# meant for the VM (it once left ol with an empty env file).
t_vm_ssh_stdin_reaches_vm() {
  (
    new_sandbox
    PVE_HOST=pve-test
    # shellcheck disable=SC2317,SC2329 # called by vm_ip, inside vm_ssh
    on_host() { cat >/dev/null; echo '[{"name":"eth0","ip-addresses":[{"ip-address-type":"ipv4","ip-address":"192.0.2.5"}]}]'; }
    ssh() { cat >"$SANDBOX/got"; }
    printf 'ROLE=ol\n' | vm_ssh ol 'sudo install -m 0600 /dev/stdin /x' &&
      [ "$(cat "$SANDBOX/got")" = ROLE=ol ]
  )
}
t_push_env_refuses_a_mismatch() {
  local out rc=0
  out="$( (
    new_sandbox
    ENV_RENDERED="$SANDBOX/env" && printf 'ROLE=ol\n' >"$ENV_RENDERED"
    vm_ssh() { case "$2" in *install*) cat >/dev/null ;; *sha256sum*) echo e3b0c44298fc ;; *) echo "vm_ssh $*" ;; esac; }
    push_vm_env ol
  ) 2>&1)" || rc=$?
  [ "$rc" = 1 ] && grep -q 'does not match' <<<"$out" && ! grep -q 'systemctl start' <<<"$out"
}

# The restore check's VM stays off until the migration turns it on: a plain provision after the merge
# must not create VM 140 or start its timer.
t_pgverify_is_off_unless_enabled() {
  [ "$(unset PGVERIFY_ENABLED; managed_roles | tr '\n' ' ')" = "fetcher ol worldcat wikidata " ] &&
    [ "$(PGVERIFY_ENABLED=0; managed_roles | tr '\n' ' ')" = "fetcher ol worldcat wikidata " ] &&
    [ "$(PGVERIFY_ENABLED=1; managed_roles | tr '\n' ' ')" = "fetcher ol worldcat wikidata pgverify " ]
}
# Every loop over the VMs goes through managed_roles, so none of them can reach a VM that was not asked for.
t_no_role_loop_names_pgverify() {
  ! grep -nE 'for role in .*pgverify' "$HS_DIR/provision" "$HS_DIR"/lib/*.sh &&
    grep -q 'for role in $(managed_roles)' "$HS_DIR/provision"
}
# verify_vms and the egress checks, with everything that reaches a machine replaced by a line of output.
verify_output() {
  on_host() { echo "on_host $*"; }
  vm_ssh() { echo "vm_ssh $*"; }
  vm_ip() { echo 192.0.2.5; }
  probe_rc() { echo 1; }
  expect() { echo "expect $1"; }
  expect_blocked() { echo "expect_blocked $1"; }
  verify_vms 2>&1
  verify_pgverify_egress 2>&1
}
t_verify_skips_pgverify_when_off() {
  local out
  out="$(unset PGVERIFY_ENABLED; verify_output)"
  grep -q 'fetcher: running' <<<"$out" && ! grep -qE '(on_host|vm_ssh|expect|expect_blocked) .*pgverify' <<<"$out" || return 1
  out="$(PGVERIFY_ENABLED=1; verify_output)"
  grep -q 'pgverify: pg-restore-verify.timer' <<<"$out" && grep -q 'egress: pgverify reaches' <<<"$out"
}

# Every service's CPU cap must fit inside the ol VM (build and recommender).
t_build_cpus_fit_vm() {
  local cpus found=0
  vm_spec ol || return 1
  while read -r cpus; do
    found=1
    [ "$cpus" -le "$CORES" ] || return 1
  done < <(sed -n 's/^ *cpus: *\([0-9]*\)$/\1/p' "$HS_DIR/compose.ol.yml")
  [ "$found" = 1 ]
}

check "secrets: a value ending in a single = keeps it" t_single_trailing_equals
check "secrets: a value ending in == keeps both" t_double_trailing_equals
check "secrets: an = inside a value is kept" t_equals_in_middle
check "secrets: a last line without a newline is read" t_last_line_without_newline
check "secrets: comments, lowercase keys and lines with no = are ignored" t_non_matching_lines_ignored
check "secrets: a value is data, never run" t_value_is_not_shell
check "secrets: a failing sops dies" t_failing_sops_dies
check "valid_ref accepts branch names and refuses shell, spaces and leading dashes" t_valid_refs
check "provision --ref with a bad ref dies before decrypting or reaching the host" t_provision_rejects_bad_ref
check "a bad ref stored on the host is refused" t_host_state_rejects_bad_stored_ref
check "put_host writes under umask 077, then sets the mode" t_put_host_mode
check "the house's public IPv4 is read from the trace" t_house_ip_read
check "an unreadable or non-IPv4 trace fails instead of returning nothing" t_house_ip_unreadable_fails
check "the firewall step dies before writing anything when the public IPv4 can't be read" t_firewall_dies_without_house_ip
check "firewall files follow the host's roles" t_firewall_files_follow_roles
check "firewall files are written in ascending VMID order" t_firewall_pairs_ascend_by_vmid
check "the firewall step never asks for the house IPv4 without fetcher or pgverify" t_firewall_skips_house_ip_without_vmbr1_roles
check "lan_control_role is the first LAN role the host manages" t_lan_control_role
check "verify_vms skips services of roles the host lacks" t_verify_vms_skips_absent_roles
check "egress_control falls back to the host when no LAN VM exists" t_egress_control_falls_back_to_host
check "--recovery re-checks the pre-existing guests after the reboot" t_recovery_rechecks_guests
check "running_foreign_vmids ignores 110, 120, 130 and 150 and stopped guests" t_foreign_vmids_ignore_ours
check "running_foreign_vmids ignores 140 (pgverify) too" t_foreign_vmids_ignore_pgverify
check "vm_ssh to ol passes its stdin to the VM, not to the host lookup" t_vm_ssh_stdin_reaches_vm
check "an env file that lands different from what was sent stops before the deploy" t_push_env_refuses_a_mismatch
check "the build's cpus cap fits in the ol VM's vCPUs" t_build_cpus_fit_vm
check "pgverify is not a managed VM unless PGVERIFY_ENABLED=1" t_pgverify_is_off_unless_enabled
check "provision and verify loop over managed_roles, never a literal pgverify" t_no_role_loop_names_pgverify
check "--verify leaves VM 140 alone when it is off" t_verify_skips_pgverify_when_off

# --- tunnels per role ----------------------------------------------------------
# state_host: on_host runs its command locally against a sandbox HOST_STATE.
state_host() { new_sandbox; HOST_STATE="$SANDBOX/hs"; mkdir -p "$HOST_STATE"; on_host() { bash -c "$*"; }; }
# Older checkouts read tunnels-enabled and treat a missing one as "tunnels off", so the flag stays and a
# marker records that the per-role files were made from it.
t_legacy_flag_migrates() {
  (state_host; : >"$HOST_STATE/tunnels-enabled"; HOST_ROLES='fetcher ol worldcat wikidata pgverify'
    load_host_state "" || exit 1
    [ "$TUNNEL_ROLES_ON" = 'fetcher ol worldcat wikidata' ] && [ -e "$HOST_STATE/tunnels-enabled" ] &&
      [ -e "$HOST_STATE/tunnels-migrated" ] && [ ! -e "$HOST_STATE/tunnel-enabled.pgverify" ] &&
      [ -e "$HOST_STATE/tunnel-enabled.fetcher" ] && [ -e "$HOST_STATE/tunnel-enabled.ol" ] &&
      [ -e "$HOST_STATE/tunnel-enabled.worldcat" ] && [ -e "$HOST_STATE/tunnel-enabled.wikidata" ])
}
# Once the marker exists the per-role files alone decide: a role turned off under the new code stays off.
t_legacy_migration_runs_once() {
  (state_host; : >"$HOST_STATE/tunnels-enabled"; : >"$HOST_STATE/tunnels-migrated"
    : >"$HOST_STATE/tunnel-enabled.fetcher"; HOST_ROLES='fetcher ol'
    load_host_state "" || exit 1
    [ "$TUNNEL_ROLES_ON" = fetcher ] && [ ! -e "$HOST_STATE/tunnel-enabled.ol" ] && [ -e "$HOST_STATE/tunnels-enabled" ])
}
# A host with no tunnel roles still gets the marker, and keeps the flag.
t_legacy_migration_marks_a_host_with_no_tunnel_roles() {
  (state_host; : >"$HOST_STATE/tunnels-enabled"; HOST_ROLES=''
    load_host_state "" || exit 1
    [ -e "$HOST_STATE/tunnels-migrated" ] && [ -e "$HOST_STATE/tunnels-enabled" ] && [ -z "$TUNNEL_ROLES_ON" ])
}
# A failure part-way leaves no marker, so the next run repeats the migration.
t_legacy_migration_failure_leaves_no_marker() {
  (state_host; : >"$HOST_STATE/tunnels-enabled"; HOST_ROLES='fetcher ol'
    # shellcheck disable=SC2317,SC2329 # called by load_host_state
    on_host() { local c="$*"; bash -c "${c//tunnel-enabled.ol/missing-dir/tunnel-enabled.ol}"; }
    load_host_state "" 2>/dev/null
    [ ! -e "$HOST_STATE/tunnels-migrated" ] && [ -e "$HOST_STATE/tunnels-enabled" ])
}
t_new_role_starts_off() {
  (state_host; : >"$HOST_STATE/tunnel-enabled.ol"; HOST_ROLES='ol fetcher'
    load_host_state "" && role_tunnel_on ol && ! role_tunnel_on fetcher)
}
t_enable_one_role() {
  (state_host; : >"$HOST_STATE/tunnel-enabled.ol"; : >"$HOST_STATE/tunnels-enabled"; HOST_ROLES='ol fetcher' FETCHER_TUNNEL_TOKEN=t OL_TUNNEL_TOKEN=t
    write_snippet() { echo "snippet $1" >>"$SANDBOX/acts"; }; push_vm_env() { echo "push $1" >>"$SANDBOX/acts"; }
    load_host_state "" && enable_tunnels fetcher || exit 1
    [ -e "$HOST_STATE/tunnel-enabled.fetcher" ] && role_tunnel_on fetcher && [ -e "$HOST_STATE/tunnels-enabled" ] &&
      [ "$(xargs <"$SANDBOX/acts")" = 'snippet fetcher push fetcher' ])
}
t_disable_one_role() {
  (state_host; : >"$HOST_STATE/tunnel-enabled.ol"; : >"$HOST_STATE/tunnel-enabled.fetcher"; : >"$HOST_STATE/tunnels-enabled"; HOST_ROLES='ol fetcher'
    write_snippet() { :; }; push_vm_env() { echo "push $1" >>"$SANDBOX/acts"; }
    load_host_state "" && disable_tunnels fetcher || exit 1
    [ ! -e "$HOST_STATE/tunnel-enabled.fetcher" ] && [ -e "$HOST_STATE/tunnel-enabled.ol" ] && ! role_tunnel_on fetcher &&
      [ -e "$HOST_STATE/tunnels-enabled" ] &&
      [ "$(xargs <"$SANDBOX/acts")" = 'push fetcher' ])
}
t_enable_refuses() {
  local role out rc
  for role in worldcat pgverify fetcher; do # not this host's; never has a tunnel; token blank
    rc=0
    # die exits the subshell, so the state listing is printed by an EXIT trap, not by a command after it.
    out="$( (state_host; trap 'ls "$HOST_STATE"' EXIT
      HOST_NAME=ultra HOST_ROLES='ol fetcher pgverify' OL_TUNNEL_TOKEN=t; unset FETCHER_TUNNEL_TOKEN
      write_snippet() { echo acted; }; push_vm_env() { echo acted; }
      load_host_state "" && enable_tunnels "$role") 2>&1)" || rc=$?
    [ "$rc" = 1 ] && grep -q "$role" <<<"$out" && ! grep -q 'acted\|tunnel-enabled' <<<"$out" || return 1
  done
  grep -q 'FETCHER_TUNNEL_TOKEN' <<<"$out"
}
t_verify_vms_notes_a_standby() {
  local out
  # shellcheck disable=SC2317,SC2329 # called by verify_vms
  out="$(HOST_ROLES='ol fetcher'; TUNNEL_ROLES_ON=ol; on_host() { return 0; }; vm_ssh() { return 0; }; verify_vms)"
  grep -qx 'NOTE  fetcher: tunnel is off (standby: no pings, no publishing)' <<<"$out" && ! grep -q 'NOTE  ol:' <<<"$out"
}
check "the legacy tunnels flag becomes one file per tunnel role, is kept, and leaves a marker" t_legacy_flag_migrates
check "the migration does not repeat once the marker exists" t_legacy_migration_runs_once
check "a host with no tunnel roles still gets the marker" t_legacy_migration_marks_a_host_with_no_tunnel_roles
check "a migration that fails part-way leaves no marker" t_legacy_migration_failure_leaves_no_marker
check "a role with no file starts with its tunnel off" t_new_role_starts_off
check "--enable-tunnels <role> switches that role only" t_enable_one_role
check "--disable-tunnels <role> switches that role only" t_disable_one_role
check "enabling refuses a foreign role, pgverify and a blank token before touching state" t_enable_refuses
check "verify notes each role whose tunnel is off" t_verify_vms_notes_a_standby

# --- the host is the one that was named ----------------------------------------
# identity_run <what the host's interfaces file gives: an address, "none" or "fail">: assert_host_identity
# with on_host recording every command, so a test can see that nothing but the read ran.
identity_run() {
  new_sandbox
  IDENTITY_RC=0
  IDENTITY_ANSWER="$1"
  IDENTITY_OUT="$( (HOST_NAME=ultra PVE_HOST=pve-u PVE_LAN_IPV4="${IDENTITY_WANT-192.0.2.20/24}"
    # shellcheck disable=SC2317,SC2329 # called by assert_host_identity
    on_host() {
      echo "$*" >>"$CALLS"
      case "$IDENTITY_ANSWER" in fail) return 255 ;; none) ;; *) echo "$IDENTITY_ANSWER" ;; esac
    }
    assert_host_identity) 2>&1)" || IDENTITY_RC=$?
}
t_identity_mismatch_dies_quietly() {
  identity_run 192.0.2.10/24
  [ "$IDENTITY_RC" = 1 ] &&
    grep -q 'pve-u is not ultra: its vmbr0 address does not match PVE_LAN_IPV4_ULTRA; nothing was changed' <<<"$IDENTITY_OUT" &&
    ! grep -q '192\.0\.2' <<<"$IDENTITY_OUT" && [ "$(wc -l <"$CALLS")" = 1 ] && grep -q 'interfaces' "$CALLS"
}
t_identity_match_passes() {
  identity_run 192.0.2.20/24
  [ "$IDENTITY_RC" = 0 ] && ! grep -q 'skipped' <<<"$IDENTITY_OUT"
}
t_identity_without_a_stanza_is_skipped() {
  identity_run none
  [ "$IDENTITY_RC" = 0 ] && grep -q 'identity check skipped: vmbr0 has no static IPv4 yet' <<<"$IDENTITY_OUT"
}
t_identity_unreadable_host_dies() {
  identity_run fail
  [ "$IDENTITY_RC" = 1 ] && grep -q 'could not read' <<<"$IDENTITY_OUT"
}
t_identity_needs_the_expected_address() {
  IDENTITY_WANT='' identity_run 192.0.2.10/24
  [ "$IDENTITY_RC" = 1 ] && grep -q 'set PVE_LAN_IPV4_ULTRA in secrets/home-server.env' <<<"$IDENTITY_OUT" && [ ! -s "$CALLS" ]
}
check "assert_host_identity dies on another host's address, prints neither address, and runs nothing but the read" t_identity_mismatch_dies_quietly
check "assert_host_identity passes when the vmbr0 address is the expected one" t_identity_match_passes
check "assert_host_identity skips, and says so, when vmbr0 has no static IPv4 yet" t_identity_without_a_stanza_is_skipped
check "assert_host_identity dies when the host cannot be read" t_identity_unreadable_host_dies
check "assert_host_identity dies when PVE_LAN_IPV4 is not set, before reaching the host" t_identity_needs_the_expected_address

# --- a VM provision creates starts with its tunnel off ---------------------------
# ensure_run <qm list outcome: absent|present|fail> [rm exit status]: ensure_vm fetcher with the host and
# the slow steps replaced by recorders. $CALLS gets one line per step, in order; the env the VM was given is
# copied to $SANDBOX/env, and TUNNEL_ROLES_ON afterwards to $SANDBOX/roles.
ensure_run() {
  new_sandbox
  echo "ssh-ed25519 AAAATEST test@example.com" >"$SANDBOX/key.pub"
  ENSURE_RC=0
  (
    ensure_env
    LIST=$1 RM_RC=${2:-0}
    # shellcheck disable=SC2317,SC2329 # called by ensure_vm
    on_host() {
      echo "on_host $*" >>"$CALLS"
      case "$*" in
        "qm list") [ "$LIST" != fail ] || return 255; printf ' VMID NAME STATUS\n'; [ "$LIST" != present ] || printf ' 120 fetcher running\n' ;;
        "rm -f "*) return "$RM_RC" ;;
      esac
    }
    ensure_image() { echo ensure_image >>"$CALLS"; }
    put_host() { echo "put_host $2" >>"$CALLS"; }
    create_vm() { echo create_vm >>"$CALLS"; }
    wait_for_first_boot() { echo "wait_for_first_boot $1" >>"$CALLS"; }
    converge_vm_settings() { echo converge_vm_settings >>"$CALLS"; }
    vm_ssh() { echo 'status: done'; }
    push_vm_env() { echo "push_vm_env $1" >>"$CALLS"; }
    ensure_vm fetcher
    keep_ensure_results
  ) >"$SANDBOX/log/out" 2>&1 || ENSURE_RC=$?
}
# line_of <pattern>: the line number of the first recorded call that matches.
line_of() { grep -nE "$1" "$CALLS" | head -1 | cut -d: -f1; }
t_new_vm_clears_a_leftover_flag_first() {
  ensure_run absent
  local rm_line snip_line create_line
  rm_line="$(line_of '^on_host rm -f .*tunnel-enabled\.fetcher$')"
  snip_line="$(line_of '^put_host .*fetcher-user-data')"
  create_line="$(line_of '^create_vm$')"
  [ "$ENSURE_RC" = 0 ] && [ -n "$rm_line" ] && [ -n "$snip_line" ] && [ -n "$create_line" ] &&
    [ "$rm_line" -lt "$snip_line" ] && [ "$rm_line" -lt "$create_line" ] &&
    grep -qx 'TUNNELS_ENABLED=0' "$SANDBOX/env" && grep -qx 'HC_HEARTBEAT=' "$SANDBOX/env" && grep -qx 'HC_DEPLOY=' "$SANDBOX/env" &&
    [ "$(cat "$SANDBOX/roles")" = ol ] && grep -q 'cleared a leftover tunnel-enabled.fetcher' "$SANDBOX/changes"
}
t_existing_vm_keeps_its_flag() {
  ensure_run present
  [ "$ENSURE_RC" = 0 ] && ! called 'rm -f' && ! called '^create_vm' && called '^push_vm_env fetcher' &&
    grep -qx 'TUNNELS_ENABLED=1' "$SANDBOX/env" && grep -qx 'HC_HEARTBEAT=https://hc.test/f-beat' "$SANDBOX/env" &&
    grep -qx 'HC_DEPLOY=https://hc.test/f-deploy' "$SANDBOX/env" && [ "$(cat "$SANDBOX/roles")" = 'ol fetcher' ]
}
t_failed_listing_is_not_absence() {
  ensure_run fail
  [ "$ENSURE_RC" = 1 ] && ! called 'rm -f' && ! called '^create_vm' && ! called '^put_host'
}
t_failed_clear_stops_before_the_snippet() {
  ensure_run absent 1
  [ "$ENSURE_RC" = 1 ] && called 'rm -f' && ! called '^put_host' && ! called '^create_vm'
}
check "a new VM's leftover tunnel flag is cleared before its snippet and before qm create" t_new_vm_clears_a_leftover_flag_first
check "an existing VM keeps its tunnel flag and its live env" t_existing_vm_keeps_its_flag
check "a failed VM listing dies instead of reading as an absent VM" t_failed_listing_is_not_absence
check "a failed flag removal stops before the snippet and qm create" t_failed_clear_stops_before_the_snippet

# --- verify on the post-move host shapes -------------------------------------------
# Every command that reaches a machine is replaced by a line in $CALLS.
t_egress_on_a_fetcher_only_host() {
  new_sandbox
  (HOST_ROLES=fetcher
    # shellcheck disable=SC2317,SC2329 # called by verify_egress
    on_host() {
      echo "on_host $*" >>"$CALLS"
      case "$*" in
        *'ip -4 -o addr show vmbr0'*) echo 192.0.2.10 ;;
        *'ip -4 route show default'*) echo 192.0.2.1 ;;
      esac
    }
    vm_ip() { echo "vm_ip $*" >>"$CALLS"; echo 192.0.2.5; }
    # shellcheck disable=SC2317,SC2329
    vm_ssh() { echo "vm_ssh $*" >>"$CALLS"; }
    # shellcheck disable=SC2317,SC2329
    tcp_from_vm() { echo "tcp_from_vm $*" >>"$CALLS"; [ "$2" != 1.1.1.1 ] || return 0; return 124; }
    # shellcheck disable=SC2317,SC2329
    tcp_from_fetcher_container() { echo "tcp_from_fetcher_container $*" >>"$CALLS"; [ "$1" != www.wikipedia.org ] || return 0; return 124; }
    house_public_ipv4() { echo 203.0.113.7; }
    host_global_ipv6() { return 2; }
    verify_egress) >"$SANDBOX/log/out" 2>&1
  ! called 'vm_ip ol' && ! called 'tcp_from_vm ol' && ! grep -qE '(vm_ip|tcp_from_vm|vm_ssh) (ol|worldcat|wikidata)' "$CALLS" &&
    called "^on_host timeout 5 bash -c '</dev/tcp/192.0.2.1/53'" &&
    grep -q 'egress control: the host reaches the house' "$SANDBOX/log/out" &&
    grep -q 'PASS  egress: fetcher cannot reach 192.0.2.1:53' "$SANDBOX/log/out" &&
    grep -q "PASS  egress: fetcher container cannot reach the house's public IPv4 on 443" "$SANDBOX/log/out" &&
    ! grep -q '^FAIL' "$SANDBOX/log/out"
}
t_pgverify_egress_without_a_fetcher() {
  new_sandbox
  (HOST_ROLES='worldcat wikidata pgverify' PGVERIFY_ENABLED=1
    # shellcheck disable=SC2317,SC2329 # called by verify_pgverify_egress
    on_host() {
      echo "on_host $*" >>"$CALLS"
      case "$*" in
        *'ip -4 -o addr show vmbr0'*) echo 192.0.2.10 ;;
        *'ip -4 route show default'*) echo 192.0.2.1 ;;
      esac
    }
    vm_ip() { echo "vm_ip $*" >>"$CALLS"; echo 192.0.2.5; }
    # shellcheck disable=SC2317,SC2329
    vm_ssh() { echo "vm_ssh $*" >>"$CALLS"; }
    # shellcheck disable=SC2317,SC2329
    tcp_from_vm() { echo "tcp_from_vm $*" >>"$CALLS"; [ "$2" != 1.1.1.1 ] || return 0; return 124; }
    verify_pgverify_egress) >"$SANDBOX/log/out" 2>&1
  ! grep -q 'fetcher' "$CALLS" && called 'vm_ip worldcat' && grep -q 'PASS  egress: pgverify cannot reach 10.20.0.1:22' "$SANDBOX/log/out" &&
    ! grep -q 'inbound: the fetcher' "$SANDBOX/log/out" && ! grep -q '^FAIL' "$SANDBOX/log/out"
}
t_recovery_crashes_only_this_hosts_roles() {
  new_sandbox
  (HOST_ROLES=fetcher
    # shellcheck disable=SC2317,SC2329 # called by verify_recovery
    crash_service() { echo "crash_service $*" >>"$CALLS"; }
    on_host() { echo "on_host $*" >>"$CALLS"; }
    vm_ssh() { echo "vm_ssh $*" >>"$CALLS"; }
    sleep() { :; }; verify_host() { :; }; verify_vms() { :; }; verify_egress() { :; }; verify_foreign_guests() { :; }
    verify_recovery "") >"$SANDBOX/log/out" 2>&1
  [ "$(grep -c '^crash_service' "$CALLS")" = 1 ] && called '^crash_service fetcher the-greatest-fetcher-1' &&
    ! called 'vm_ssh (ol|worldcat|wikidata)'
}
t_a_log_only_host_without_its_file_fails_verify() {
  local out
  out="$(HOST_NAME=ultra HOST_NIC_WATCHDOG_LOG_ONLY=1 HOST_QUIRKS='' NIC=nic0
    # shellcheck disable=SC2317,SC2329 # called by verify_host_nic
    on_host() { case "$*" in 'test -e '*) return 1 ;; *) return 0 ;; esac; }
    verify_host_nic)"
  grep -q '^FAIL  host: nic-watchdog log-only file exists' <<<"$out"
}
t_foreign_vmids_on_a_host_with_no_roles() {
  local out
  out="$(HOST_ROLES=''
    # shellcheck disable=SC2317,SC2329 # called by running_foreign_vmids
    on_host() { printf '%s\n' ' VMID NAME STATUS' ' 101 mb running' ' 110 ol running' ' 120 fetcher running' ' 140 pgverify stopped'; }
    running_foreign_vmids | xargs)"
  [ "$out" = '101 110 120' ]
}
check "verify_egress on a fetcher-only host names no LAN VM and uses the host as its control" t_egress_on_a_fetcher_only_host
check "verify_pgverify_egress on a host with no fetcher names no fetcher" t_pgverify_egress_without_a_fetcher
check "verify_recovery crashes only the services of this host's roles" t_recovery_crashes_only_this_hosts_roles
check "a host declared log-only fails verify when its log-only file is missing" t_a_log_only_host_without_its_file_fails_verify
check "running_foreign_vmids on a host with no roles lists every running guest" t_foreign_vmids_on_a_host_with_no_roles

# --- NIC watchdog provisioning -------------------------------------------------
LIVE_IFACES=$'auto lo\niface lo inet loopback\n\niface eno1 inet manual\n\tpost-up /usr/sbin/ethtool -K eno1 tso off gso off\n\nauto vmbr0\niface vmbr0 inet static\n\taddress 192.0.2.10/24\n\tgateway 192.0.2.1\n\tbridge-ports eno1\n\tbridge-stp off\n\nauto vmbr1\niface vmbr1 inet static\n\taddress 10.20.0.1/24\n\tbridge-ports none\n'
BARE_IFACES=${LIVE_IFACES/$'\tpost-up /usr/sbin/ethtool -K eno1 tso off gso off\n'/}

t_bridge_nic_reads_port() {
  [ "$(bridge_nic <<<"$LIVE_IFACES")" = eno1 ]
}
t_bridge_nic_refuses_several() {
  ! bridge_nic <<<$'iface vmbr0 inet static\n\tbridge-ports eno1 eno2\n' >/dev/null &&
    ! bridge_nic <<<$'iface vmbr0 inet static\n\taddress 192.0.2.10/24\n' >/dev/null &&
    ! bridge_nic <<<$'iface vmbr0 inet static\n\tbridge-ports eno1\niface vmbr0 inet6 static\n\tbridge-ports eno2\n' >/dev/null
}
t_offload_line_exact() {
  [ "$(offload_line eno1)" = "post-up /usr/sbin/ethtool -K eno1 tso off gso off" ]
}

# nic_run <interfaces text> <ethtool -k text>: converge_host_nic in a subshell over a
# sandbox interfaces file. on_host runs file commands locally against the sandbox copy;
# ethtool and network_change are recorded in $CALLS. Read the result from $IFACES.
nic_run() {
  new_sandbox
  IFACES="$SANDBOX/interfaces"
  printf '%s' "$1" >"$IFACES"
  ETHTOOL_K="$2"
  (
    CHANGES=()
    on_host() {
      case "$*" in
        "ethtool -k "*) printf '%s\n' "$ETHTOOL_K" ;;
        "/usr/sbin/ethtool -K "*) echo "ethtool-set $*" >>"$CALLS" ;;
        *) local cmd="$*"; bash -c "${cmd//\/etc\/network\/interfaces/$IFACES}" ;;
      esac
    }
    network_change() { echo "network_change $1" >>"$CALLS"; "$2"; }
    converge_host_nic
  ) >"$SANDBOX/log/out" 2>&1
}
ETHTOOL_OFF=$'tcp-segmentation-offload: off\ngeneric-segmentation-offload: off'
ETHTOOL_TSO_ON=$'tcp-segmentation-offload: on\ngeneric-segmentation-offload: off'

t_existing_offload_line_left_alone() {
  nic_run "$LIVE_IFACES" "$ETHTOOL_OFF" || return 1
  [ "$(command -p cat "$IFACES")" = "${LIVE_IFACES%$'\n'}" ] && [ ! -s "$CALLS" ]
}
t_offload_line_added_once() {
  nic_run "$BARE_IFACES" "$ETHTOOL_OFF" || return 1
  [ "$(command -p grep -c 'ethtool -K eno1 tso off gso off' "$IFACES")" = 1 ] &&
    command -p grep -A1 '^iface eno1 inet manual$' "$IFACES" | command -p grep -qxF $'\tpost-up /usr/sbin/ethtool -K eno1 tso off gso off' &&
    [ "$(command -p grep -c '^network_change' "$CALLS")" = 1 ] || return 1
  # a second run over the result adds nothing
  local after
  after="$(command -p cat "$IFACES")"
  nic_run "$after" "$ETHTOOL_OFF" || return 1
  [ "$(command -p grep -c 'ethtool -K eno1 tso off gso off' "$IFACES")" = 1 ] && [ ! -s "$CALLS" ]
}
t_offload_missing_stanza_dies() {
  local text=${BARE_IFACES/iface eno1 inet manual/iface eno9 inet manual}
  if nic_run "$text" "$ETHTOOL_OFF"; then return 1; fi
  [ "$(command -p cat "$IFACES")" = "${text%$'\n'}" ] && command -p grep -q 'iface eno1 inet manual' "$SANDBOX/log/out" && [ ! -s "$CALLS" ]
}
t_offload_runtime_reapplied() {
  nic_run "$LIVE_IFACES" "$ETHTOOL_TSO_ON" || return 1
  command -p grep -q '^ethtool-set .*ethtool -K eno1 tso off gso off' "$CALLS" && ! command -p grep -q '^network_change' "$CALLS"
}
# verify_offload <interfaces text>: the verify check's predicate over a stubbed read.
verify_offload() {
  local text=$1
  ( on_host() { printf '%s' "$text"; }; host_nic_has_offload eno1 ) 2>/dev/null
}
t_verify_offload_accepts_spaces_in_stanza() {
  verify_offload "${LIVE_IFACES//$'\t'post-up/    post-up}"
}
t_verify_offload_rejects_line_under_vmbr0() {
  local text=${BARE_IFACES/$'\tgateway 192.0.2.1\n'/$'\tgateway 192.0.2.1\n\tpost-up /usr/sbin/ethtool -K eno1 tso off gso off\n'}
  ! verify_offload "$text" && verify_offload "$LIVE_IFACES"
}
t_verify_offload_failed_read_fails() {
  ! ( on_host() { return 255; }; host_nic_has_offload eno1 ) 2>/dev/null
}
t_watchdog_units_valid() {
  local t="$HS_DIR/host/systemd/nic-watchdog.timer" s="$HS_DIR/host/systemd/nic-watchdog.service"
  command -p grep -qx 'OnUnitActiveSec=1min' "$t" && command -p grep -qx 'OnBootSec=3min' "$t" &&
    command -p grep -qx 'WantedBy=timers.target' "$t" &&
    command -p grep -qx 'ExecStart=/usr/local/sbin/nic-watchdog' "$s" && command -p grep -qx 'Type=oneshot' "$s"
}
t_watchdog_env_mode() {
  new_sandbox
  local out
  out="$(
    CHANGES=()
    NIC=eno1 HC_NIC_WATCHDOG=https://hc.test/ping/abc
    on_host() { return 0; }
    put_host() { echo "put $2 ${3:-}"; case "$2" in */nic-watchdog.env) command -p cp "$1" "$SANDBOX/env.copy" ;; esac; }
    converge_host_watchdog
  )" || return 1
  grep -qx "put $HOST_STATE/nic-watchdog.env 0600" <<<"$out" &&
    grep -qx 'put /usr/local/sbin/nic-watchdog 0755' <<<"$out" &&
    [ "$(command -p cat "$SANDBOX/env.copy")" = $'NIC=eno1\nHC_NIC_WATCHDOG=https://hc.test/ping/abc' ]
}

# No ARC_MAX_BYTES: the cap written to modprobe.d is 6 GiB (VMs 54 GB + 6 GiB ARC <= 62 GB).
t_arc_default_is_6_gib() {
  local out
  out="$(
    new_sandbox
    unset ARC_MAX_BYTES
    # shellcheck disable=SC2317,SC2329 # called by converge_host_zfs
    on_host() {
      case "$*" in
        "[ -d /sys/module/zfs ]") return 0 ;;
        "cat /sys/module/zfs/parameters/zfs_arc_max") echo 6442450944 ;;
        "findmnt -no FSTYPE /") echo ext4 ;;
      esac
    }
    # shellcheck disable=SC2317,SC2329
    put_host() { command -p cat "$1"; }
    converge_host_zfs
  )"
  [ "$out" = "options zfs zfs_arc_max=6442450944" ]
}

# --- host baseline steps and quirks ---------------------------------------------
# recorder: on_host logs its command; sha256sum answers "differs" unless SAME=1.
recorder() { on_host() { echo "$*" >>"$SANDBOX/calls"; case "$*" in *sha256sum*) [ "${SAME:-0}" = 1 ] && sha256sum </dev/null | cut -d' ' -f1 || echo differs ;; esac; return "${RC:-0}"; }; }
t_ssh_dropin_reloads_on_change() {
  new_sandbox
  (recorder; converge_host_ssh) >/dev/null 2>&1 || return 1
  grep -q 'sshd -t' "$SANDBOX/calls" && grep -q 'systemctl reload ssh' "$SANDBOX/calls"
}
t_ssh_bad_config_is_removed() {
  local rc=0
  new_sandbox
  (on_host() { echo "$*" >>"$SANDBOX/calls"; case "$*" in *'sshd -t'*) return 1 ;; *sha256sum*) echo differs ;; esac; }
    converge_host_ssh) >/dev/null 2>&1 || rc=$?
  [ "$rc" = 1 ] && grep -q 'rm -f /etc/ssh/sshd_config.d/10-key-only.conf' "$SANDBOX/calls" &&
    ! grep -q 'systemctl reload ssh' "$SANDBOX/calls"
}
t_thunderbolt_needs_its_quirk() {
  new_sandbox; : >"$SANDBOX/calls"
  (recorder; HOST_QUIRKS=nic_offload_off; converge_host_thunderbolt) || return 1
  [ ! -s "$SANDBOX/calls" ] || return 1
  (recorder; HOST_QUIRKS=thunderbolt_blacklist; converge_host_thunderbolt) >/dev/null 2>&1 || return 1
  grep -q 'update-initramfs -u -k all' "$SANDBOX/calls" && grep -q 'modprobe -r thunderbolt_net thunderbolt' "$SANDBOX/calls"
}
# Without the quirk the card is found but nothing about offload is read or written.
t_nic_offload_needs_its_quirk() {
  local out
  out="$(new_sandbox; HOST_QUIRKS=thunderbolt_blacklist
    on_host() { case "$*" in 'cat /etc/network/interfaces') printf 'auto vmbr0\niface vmbr0 inet static\n\tbridge-ports nic0\n' ;; *) echo "on_host $*" ;; esac; }
    network_change() { echo "network_change $*"; }
    converge_host_nic && printf 'NIC=%s\n' "$(printenv NIC)")" || return 1
  grep -qx 'NIC=nic0' <<<"$out" && ! grep -q 'ethtool\|network_change' <<<"$out"
}
t_log_only_follows_setting() {
  (new_sandbox; HOST_STATE="$SANDBOX/hs"; mkdir -p "$HOST_STATE"; NIC=nic0
    # Only the log-only file is touched for real; every other host command is a no-op.
    on_host() { case "$*" in *nic-watchdog-log-only*) bash -c "$*" ;; esac; return 0; }
    put_host() { :; }; HOST_NIC_WATCHDOG_LOG_ONLY=1; converge_host_watchdog >/dev/null 2>&1
    [ -e "$HOST_STATE/nic-watchdog-log-only" ] || exit 1
    HOST_NIC_WATCHDOG_LOG_ONLY=0; converge_host_watchdog >/dev/null 2>&1
    [ ! -e "$HOST_STATE/nic-watchdog-log-only" ])
}
# A log-only host's watchdog must never run enforcing: the file exists before the timer starts.
t_log_only_file_precedes_timer_enable() {
  new_sandbox; : >"$SANDBOX/calls"
  (NIC=nic0 HOST_STATE=/hs HOST_NIC_WATCHDOG_LOG_ONLY=1
    on_host() {
      echo "$*" >>"$SANDBOX/calls"
      case "$*" in
        *'is-enabled --quiet'*) return 1 ;;
        'test -e '*) echo no ;;
      esac
      return 0
    }
    put_host() { :; }
    converge_host_watchdog) >/dev/null 2>&1 || return 1
  local touch_line enable_line
  touch_line="$(grep -n 'nic-watchdog-log-only' "$SANDBOX/calls" | grep -v 'test -e' | head -1 | cut -d: -f1)"
  enable_line="$(grep -n 'systemctl enable --now nic-watchdog.timer' "$SANDBOX/calls" | head -1 | cut -d: -f1)"
  [ -n "$touch_line" ] && [ -n "$enable_line" ] && [ "$touch_line" -lt "$enable_line" ]
}
t_verify_accepts_declared_log_only() {
  local out
  out="$(HOST_NAME=ultra HOST_NIC_WATCHDOG_LOG_ONLY=1 HOST_QUIRKS='' NIC=nic0; on_host() { return 0; }; verify_host_nic)"
  ! grep -q '^FAIL' <<<"$out" && grep -q 'log-only mode (hosts/ultra.env)' <<<"$out" && ! grep -q 'TSO' <<<"$out"
}
t_quirk_files_are_the_hand_written_ones() {
  [ "$(sha256sum <"$HS_DIR/host/ssh/10-key-only.conf" | cut -c1-12)" = "$(printf '%s\n' \
    '# Key-only SSH. The root password still works at the console and in the web UI.' 'PasswordAuthentication no' \
    'KbdInteractiveAuthentication no' 'PermitRootLogin prohibit-password' | sha256sum | cut -c1-12)" ] &&
    [ "$(tail -2 "$HS_DIR/host/modprobe/blacklist-thunderbolt.conf" | xargs)" = 'blacklist thunderbolt blacklist thunderbolt_net' ]
}
# converge_host runs the steps in the brief's order; the steps are recorders here.
t_converge_host_order() {
  local out
  out="$(for f in dns packages ssh thunderbolt network nic firewall watchdog; do eval "converge_host_$f() { echo $f; }"; done
    converge_host | xargs)"
  [ "$out" = 'dns packages ssh thunderbolt network nic firewall watchdog' ]
}
# The Thunderbolt verify lines exist only with the quirk; the SSH line is for every host.
# shellcheck disable=SC2317,SC2329 # the stubs are called by verify_host
t_verify_host_thunderbolt_lines_follow_quirk() {
  local with without
  with="$(HOST_QUIRKS=thunderbolt_blacklist; on_host() { return 0; }; host_reboot_current() { return 0; }; verify_host_nic() { :; }; verify_host)"
  without="$(HOST_QUIRKS=nic_offload_off; on_host() { return 0; }; host_reboot_current() { return 0; }; verify_host_nic() { :; }; verify_host)"
  grep -q 'SSH refuses password logins' <<<"$without" && ! grep -qi 'thunderbolt' <<<"$without" &&
    grep -q 'thunderbolt blacklist file in place' <<<"$with" && grep -q 'thunderbolt is not loaded' <<<"$with" &&
    grep -q 'no AER errors on the Thunderbolt port' <<<"$with"
}

check "bridge_nic reads vmbr0's port, not vmbr1's none" t_bridge_nic_reads_port
check "bridge_nic fails on several ports, none, or two vmbr0 stanzas" t_bridge_nic_refuses_several
check "offload_line is the exact interfaces line" t_offload_line_exact
check "an existing offload line means no network change and no edit" t_existing_offload_line_left_alone
check "the offload line is added once, under the NIC's stanza, through network_change" t_offload_line_added_once
check "a missing NIC stanza dies and leaves the file alone" t_offload_missing_stanza_dies
check "TSO on at runtime is turned off without a network change" t_offload_runtime_reapplied
check "verify accepts a space-indented offload line under the NIC's stanza" t_verify_offload_accepts_spaces_in_stanza
check "verify rejects an offload line that sits under vmbr0" t_verify_offload_rejects_line_under_vmbr0
check "verify fails when the interfaces file cannot be read" t_verify_offload_failed_read_fails
check "the watchdog units carry the specified schedule and command" t_watchdog_units_valid
check "the watchdog env file is sent mode 0600 with NIC and the ping URL" t_watchdog_env_mode
check "the key-only SSH drop-in is tested, then reloaded, when it changed" t_ssh_dropin_reloads_on_change
check "a drop-in sshd rejects is removed and not reloaded" t_ssh_bad_config_is_removed
check "the Thunderbolt step runs only with its quirk" t_thunderbolt_needs_its_quirk
check "the offload step runs only with its quirk, but the card is always found" t_nic_offload_needs_its_quirk
check "the log-only file follows the host setting" t_log_only_follows_setting
check "the log-only file is in place before the watchdog timer is enabled" t_log_only_file_precedes_timer_enable
check "verify accepts a declared log-only watchdog and skips offload lines without the quirk" t_verify_accepts_declared_log_only
check "the two quirk files are the hand-written ones" t_quirk_files_are_the_hand_written_ones
check "converge_host runs the steps in order" t_converge_host_order
check "verify_host's Thunderbolt lines follow the quirk" t_verify_host_thunderbolt_lines_follow_quirk
check "the ZFS ARC cap defaults to 6 GiB" t_arc_default_is_6_gib
finish
