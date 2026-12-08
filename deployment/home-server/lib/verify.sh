# deployment/home-server/lib/verify.sh
# shellcheck shell=bash
# provision --verify: everything about the box that can be checked from here.
VERIFY_FAILURES=0
ok() { echo "PASS  $1"; }
bad() { echo "FAIL  $1${2:+ -- $2}"; VERIFY_FAILURES=$((VERIFY_FAILURES + 1)); }
# expect <name> <cmd...>: the command runs in a subshell, so a `die` inside it
# fails the check instead of ending the run; its output is shown on failure.
expect() {
  local name=$1 out rc=0; shift
  out="$("$@" 2>&1)" || rc=$?
  if [ "$rc" = 0 ]; then ok "$name"; else bad "$name" "rc=$rc"; [ -z "$out" ] || printf '%s\n' "$out" | sed 's/^/        /'; fi
}

# Probes return the connection's rc: 0 reached, 124 timed out (what a DROP
# looks like), anything else is something other than a block.
# rc 101 means "no route to it" (nothing to block: the address cannot be used).
tcp_from_vm() { # tcp_from_vm <role> <host> <port>
  vm_ssh "$1" "out=\$(timeout 5 bash -c '</dev/tcp/$2/$3' 2>&1); rc=\$?; case \"\$out\" in *'Network is unreachable'*|*'Cannot assign requested address'*) exit 101;; esac; exit \$rc" >/dev/null 2>&1
}
PROBE_PY='import socket,sys
try:
    socket.create_connection((sys.argv[1], int(sys.argv[2])), 5)
except (socket.timeout, TimeoutError):
    sys.exit(124)
except OSError as e:
    import errno
    sys.exit(101 if e.errno in (errno.ENETUNREACH, errno.EADDRNOTAVAIL, errno.EHOSTUNREACH) else 1)
except Exception:
    sys.exit(2)'
tcp_from_fetcher_container() {
  local b64; b64="$(printf '%s' "$PROBE_PY" | base64 -w0)"
  vm_ssh fetcher "docker exec the-greatest-fetcher-1 python -c \"import base64;exec(base64.b64decode('$b64'))\" $1 $2" >/dev/null 2>&1
}
# lan_control_role: the first managed role that sits on vmbr0 (the LAN), the one whose probes prove
# a destination is reachable at all. Nothing when the host has none.
lan_control_role() {
  local role
  for role in $(managed_roles); do
    case "$role" in ol | worldcat | wikidata) echo "$role"; return 0 ;; esac
  done
  return 0
}
# egress_control <host> <port>: the positive control for a blocked-egress probe. A LAN VM when there is
# one; otherwise the host itself (it reaches everything the fetcher must not).
egress_control() {
  local role; role="$(lan_control_role)"
  if [ -n "$role" ]; then tcp_from_vm "$role" "$1" "$2"; else on_host "timeout 5 bash -c '</dev/tcp/$1/$2'"; fi
}
# control_name: what messages call the control used.
control_name() { local role; role="$(lan_control_role)"; echo "${role:-the host}"; }

# probe_rc <fn> <args...>: the rc, even from a `die` in the subshell.
probe_rc() { local rc=0; ("$@") || rc=$?; echo "$rc"; }

# expect_blocked <name> <rc> [extra rc accepted as "no route"]
expect_blocked() {
  local name=$1 rc=$2 alt=${3:-}
  if [ "$rc" = 124 ] || { [ -n "$alt" ] && [ "$rc" = "$alt" ]; }; then ok "$name"
  elif [ "$rc" = 0 ]; then bad "$name" "it connected"
  else bad "$name" "probe failed with rc=$rc, not a timeout, so this proves nothing"; fi
}

# The host's one stable global IPv6 address (no ULA, no temporary); fails
# unless exactly one candidate remains. Callers must never print it.
# Returns 2 when there is none at all (a v4-only house), 1 when ambiguous.
host_global_ipv6() {
  local list
  list="$(on_host "ip -6 -o addr show vmbr0 scope global | grep -v temporary | awk '{print \$4}' | cut -d/ -f1")" || return 1
  list="$(printf '%s\n' "$list" | grep -vE '^f[cd]' | grep . || true)"
  [ -n "$list" ] || return 2
  [ "$(printf '%s\n' "$list" | wc -l)" = 1 ] || return 1
  printf '%s\n' "$list"
}

verify_host() {
  expect "host: apt update is clean" on_host "! apt-get update -q 2>&1 | grep -qE '^(E|Err):|401 +Unauthorized'"
  # shellcheck disable=SC2016 # the remote shell expands these
  expect "host: enterprise repos disabled" on_host 'for f in $(grep -l enterprise.proxmox.com /etc/apt/sources.list.d/*.sources 2>/dev/null); do grep -q "^Enabled: no" $f || exit 1; done'
  expect "host: ZFS module and kernel are current (no reboot pending)" host_reboot_current
  expect "host: unattended-upgrades installed" on_host "dpkg -s unattended-upgrades"
  expect "host: nothing listens on 111 (tcp or udp)" on_host "! ss -lntuH 'sport = :111' | grep -q ."
  expect "host: firewall running" on_host "pve-firewall status | grep -q 'enabled/running'"
  expect "host: IPv4 forwarding on" on_host "[ \$(sysctl -n net.ipv4.ip_forward) = 1 ]"
  expect "host: IPv6 forwarding off" on_host "[ \$(sysctl -n net.ipv6.conf.all.forwarding) = 0 ]"
  expect "host: vmbr0 has IPv4" on_host "ip -4 -o addr show vmbr0 | grep -q inet"
  expect "host: SSH refuses password logins" on_host "sshd -T | grep -qx 'passwordauthentication no'"
  if host_has_quirk thunderbolt_blacklist; then
    expect "host: thunderbolt blacklist file in place" host_file_matches "$HS_DIR/host/modprobe/blacklist-thunderbolt.conf" /etc/modprobe.d/blacklist-thunderbolt.conf
    expect "host: thunderbolt is not loaded" on_host "! test -d /sys/module/thunderbolt"
    expect "host: no AER errors on the Thunderbolt port" on_host "grep -qx 'TOTAL_ERR_NONFATAL 0' /sys/bus/pci/devices/0000:80:1b.4/aer_dev_nonfatal"
  fi
  verify_host_nic
}

# verify_host_nic: runs before verify_idempotent, so NIC may not be exported yet.
verify_host_nic() {
  local nic="${NIC:-}"
  if [ -z "$nic" ]; then
    nic="$(bridge_nic <<<"$(on_host "cat /etc/network/interfaces")")" || { bad "host: could not find the uplink NIC under vmbr0"; return 0; }
  fi
  expect "host: nic-watchdog.timer enabled" on_host "systemctl is-enabled --quiet nic-watchdog.timer"
  expect "host: nic-watchdog.timer active" on_host "systemctl is-active --quiet nic-watchdog.timer"
  if host_has_quirk nic_offload_off; then
    expect "host: TSO off on $nic" on_host "ethtool -k $nic | grep -qx 'tcp-segmentation-offload: off'"
    expect "host: GSO off on $nic" on_host "ethtool -k $nic | grep -qx 'generic-segmentation-offload: off'"
    expect "host: $nic offload line in /etc/network/interfaces" host_nic_has_offload "$nic"
  fi
  # A host that declares log-only mode must be in it; a log-only watchdog elsewhere is a leftover.
  if [ "${HOST_NIC_WATCHDOG_LOG_ONLY:-0}" = 1 ]; then
    expect "host: nic-watchdog log-only file exists" on_host "test -e $HOST_STATE/nic-watchdog-log-only"
    echo "NOTE  host: nic-watchdog is in log-only mode (hosts/${HOST_NAME:-}.env)"
  else
    expect "host: nic-watchdog is not in log-only mode" on_host "! test -e $HOST_STATE/nic-watchdog-log-only"
  fi
}

verify_vms() {
  local role
  for role in $(managed_roles); do
    vm_spec "$role"
    expect "$role: running" on_host "qm status $VMID | grep -q running"
    expect "$role: starts on boot" on_host "qm config $VMID | grep -qx 'onboot: 1'"
    expect "$role: cloud-init done" vm_ssh "$role" "cloud-init status | grep -q done"
    expect "$role: cloud-init instance-id is pinned" vm_ssh "$role" "sudo grep -qx the-greatest-$role /var/lib/cloud/data/instance-id"
    # A copy with its tunnel off is built but quiet, so its checks above pass while it serves nothing.
    if [ "$role" != pgverify ] && ! role_tunnel_on "$role"; then
      echo "NOTE  $role: tunnel is off (standby: no pings, no publishing)"
    fi
  done
  # Only the services of roles this host has: after a move the old VM may still run here, unmanaged.
  [ -n "${HOST_ROLES:-}" ] || echo "SKIP  this host runs no managed VMs"
  if host_has_role ol; then
    expect "ol: recommender-train.timer is enabled" vm_ssh ol "systemctl is-enabled --quiet recommender-train.timer"
  fi
  if host_has_role wikidata; then
    expect "wikidata: wikidata-refresh.timer is enabled" vm_ssh wikidata "systemctl is-enabled --quiet wikidata-refresh.timer"
  fi
  if host_has_role pgverify; then
    if pgverify_enabled; then
      expect "pgverify: pg-restore-verify.timer is enabled" vm_ssh pgverify "systemctl is-enabled --quiet pg-restore-verify.timer"
      expect "pgverify: has no heartbeat timer (it runs no always-on service)" vm_ssh pgverify "! systemctl is-enabled --quiet the-greatest-heartbeat.timer"
      expect "pgverify: the data disk is mounted at /mnt/pgverify" vm_ssh pgverify "mountpoint -q /mnt/pgverify"
    else
      echo "SKIP  the restore check VM is off (PGVERIFY_ENABLED is not 1)"
    fi
  fi
  if host_has_role fetcher; then
    expect "fetcher: /health answers" vm_ssh fetcher "curl -fsS 127.0.0.1:8081/health"
  fi
  if host_has_role ol; then
    if vm_ssh ol "test -f /srv/ol-data/current-version"; then
      expect "ol: /version answers" vm_ssh ol "curl -fsS 127.0.0.1:8080/version"
    else
      echo "SKIP  ol: no Open Library version yet (first build running or failed: journalctl -u ol-refresh)"
    fi
  fi
  if host_has_role worldcat; then
    if vm_ssh worldcat "test -f /srv/wc-data/current-version"; then
      expect "worldcat: /version answers" vm_ssh worldcat "curl -fsS 127.0.0.1:8082/version"
    else
      echo "SKIP  worldcat: no WorldCat version yet (copy the artifact and write current-version: docs/features/worldcat-data-service.md)"
    fi
  fi
  if host_has_role wikidata; then
    if vm_ssh wikidata "test -f /srv/wd-data/current-version"; then
      expect "wikidata: /version answers" vm_ssh wikidata "curl -fsS 127.0.0.1:8083/version"
    else
      echo "SKIP  wikidata: no Wikidata version yet (first build running or failed: journalctl -u wikidata-refresh)"
    fi
  fi
}

# A probe that fails for everyone proves nothing: each target is first reached
# from a LAN VM (or the host, when it has none), and only then must the fetcher
# fail to reach it. "Blocked" means a timeout; any other failure is reported as
# a broken probe. Only a host with a fetcher has anything to check.
verify_egress() {
  host_has_role fetcher || return 0
  local lan_ip router ctl ctl_ip="" target host port rc host6 rc6=0 targets
  ctl="$(control_name)"
  lan_ip="$(on_host "ip -4 -o addr show vmbr0 | awk '{print \$4}' | cut -d/ -f1 | head -1")"
  router="$(on_host "ip -4 route show default dev vmbr0 | awk '{print \$3}' | head -1")"
  targets=("10.20.0.1:8006" "10.20.0.1:22" "$lan_ip:8006")
  if [ -n "$(lan_control_role)" ]; then
    ctl_ip="$(vm_ip "$(lan_control_role)")"
    targets+=("$ctl_ip:22")
  fi
  targets+=("$router:53")
  expect "egress control: fetcher VM probe works" tcp_from_vm fetcher 1.1.1.1 443
  expect "egress control: host reaches 10.20.0.1:8006" on_host "timeout 5 bash -c '</dev/tcp/10.20.0.1/8006'"
  expect "egress control: host reaches 10.20.0.1:22" on_host "timeout 5 bash -c '</dev/tcp/10.20.0.1/22'"
  for target in "${targets[@]}"; do
    host="${target%:*}" port="${target##*:}"
    if [ "$host" != 10.20.0.1 ] && ! egress_control "$host" "$port"; then
      bad "egress control: $ctl cannot reach $target either, so this probe proves nothing"; continue
    fi
    rc="$(probe_rc tcp_from_vm fetcher "$host" "$port")"
    expect_blocked "egress: fetcher cannot reach $target" "$rc"
    rc="$(probe_rc tcp_from_fetcher_container "$host" "$port")"
    expect_blocked "egress: fetcher container cannot reach $target" "$rc"
  done

  # The host's own global IPv6 address, read here and never printed.
  host6="$(host_global_ipv6)" || rc6=$?
  if [ "$rc6" = 2 ]; then
    echo "SKIP  egress: the host has no global IPv6 address, so there is no public IPv6 to probe"
  elif [ -z "$host6" ]; then
    bad "egress: the host does not have exactly one stable global IPv6 address to probe"
  else
    if egress_control "$host6" 22; then
      ok "egress control: $ctl reaches the host's public IPv6 on 22"
      rc="$(probe_rc tcp_from_vm fetcher "$host6" 22)"
      expect_blocked "egress: fetcher cannot reach the host's public IPv6" "$rc" 101
      rc="$(probe_rc tcp_from_fetcher_container "$host6" 22)"
      expect_blocked "egress: fetcher container cannot reach the host's public IPv6" "$rc" 101
    else
      bad "egress control: $ctl cannot reach the host's public IPv6 on 22, so this probe proves nothing"
    fi
  fi

  # The house's public IPv4: the router hairpins it to its own admin pages, so
  # it is a LAN destination in disguise (120.fw, set house_public). Read here,
  # so an address the ISP has changed since the last provision run fails here.
  # Never printed.
  local house_ip=""
  house_ip="$(house_public_ipv4)" || house_ip=""
  if [ -z "$house_ip" ]; then
    bad "egress: could not read the house's public IPv4 to probe"
  else
    for port in 80 443; do
      if ! egress_control "$house_ip" "$port"; then
        bad "egress control: $ctl cannot reach the house's public IPv4 on $port, so this probe proves nothing"; continue
      fi
      ok "egress control: $ctl reaches the house's public IPv4 on $port"
      rc="$(probe_rc tcp_from_vm fetcher "$house_ip" "$port")"
      expect_blocked "egress: fetcher cannot reach the house's public IPv4 on $port" "$rc"
      rc="$(probe_rc tcp_from_fetcher_container "$house_ip" "$port")"
      expect_blocked "egress: fetcher container cannot reach the house's public IPv4 on $port" "$rc"
    done
  fi
  expect "egress: fetcher has no IPv6 address" vm_ssh fetcher "! ip -6 -o addr | grep -v ' lo ' | grep -q inet6"
  expect "egress: IPv6 is off on the fetcher's eth0" vm_ssh fetcher "grep -qx 1 /proc/sys/net/ipv6/conf/eth0/disable_ipv6"
  expect "egress: fetcher reaches the public internet" vm_ssh fetcher "curl -fsS -m 10 -o /dev/null https://www.wikipedia.org"
  expect "egress: fetcher container reaches the public internet (DNS included)" tcp_from_fetcher_container www.wikipedia.org 443
}

# pgverify holds real user data: it must reach the internet over HTTPS and nothing private, and nothing
# but the host may reach it. Each "blocked" probe is paired with a positive control, as above.
verify_pgverify_egress() {
  host_has_role pgverify && pgverify_enabled || return 0
  local lan_ip router target host port rc targets
  lan_ip="$(on_host "ip -4 -o addr show vmbr0 | awk '{print \$4}' | cut -d/ -f1 | head -1")"
  router="$(on_host "ip -4 route show default dev vmbr0 | awk '{print \$3}' | head -1")"
  targets=("10.20.0.1:8006" "10.20.0.1:22" "$lan_ip:8006")
  if [ -n "$(lan_control_role)" ]; then targets+=("$(vm_ip "$(lan_control_role)"):22"); fi
  targets+=("$router:53")
  expect "egress control: pgverify VM probe works" tcp_from_vm pgverify 1.1.1.1 443
  expect "egress: pgverify reaches the public internet over HTTPS" vm_ssh pgverify "curl -fsS -m 10 -o /dev/null https://www.wikipedia.org"
  for target in "${targets[@]}"; do
    host="${target%:*}" port="${target##*:}"
    rc="$(probe_rc tcp_from_vm pgverify "$host" "$port")"
    expect_blocked "egress: pgverify cannot reach $target" "$rc"
  done
  # Inbound: the fetcher is the only other thing on vmbr1, and it is the hostile one.
  expect "egress control: the host reaches pgverify on 22" on_host "timeout 5 bash -c '</dev/tcp/10.20.0.20/22'"
  if host_has_role fetcher; then
    rc="$(probe_rc tcp_from_vm fetcher 10.20.0.20 22)"
    expect_blocked "inbound: the fetcher cannot reach pgverify on 22" "$rc"
  fi
}

verify_idempotent() {
  CHANGES=()
  converge_host
  local role; for role in $(managed_roles); do ensure_vm "$role"; done
  if [ "${#CHANGES[@]}" = 0 ]; then ok "a second provision changes nothing"; else bad "a second provision changed: ${CHANGES[*]}"; fi
}

# --external-from user@host: a machine outside the house checks the host's
# public address for open ports: its global IPv6 address, or, when the host has
# none, the house's public IPv4 (behind the router's NAT, with no port
# forwards, every port must be closed). The address is read at run time and
# never printed. A port counts as closed only when nc reports a timeout or a
# refusal; anything else (resolution, usage, no nc, ssh) fails.
verify_external() {
  local addr port out rc closed22=0 fam=-6 ctl="2606:4700:4700::1111 443" what="public IPv6" rc6=0
  addr="$(host_global_ipv6)" || rc6=$?
  if [ "$rc6" = 2 ]; then
    fam=-4 ctl="1.1.1.1 443" what="public IPv4"
    addr="$(house_public_ipv4)" || addr=""
  fi
  # The control comes first: if the external box cannot reach the internet over
  # this family at all (or ssh to it fails), nothing below means anything.
  # shellcheck disable=SC2086,SC2029 # $ctl is "host port"; built on the client on purpose
  if ssh "${SSH_OPTS[@]}" "$EXTERNAL_FROM" "nc $fam -z -w 5 $ctl" >/dev/null 2>&1; then
    ok "exposure control: $EXTERNAL_FROM reaches ${ctl% *}:${ctl#* } over IPv${fam#-}"
  else
    bad "exposure control: $EXTERNAL_FROM cannot reach ${ctl% *}:${ctl#* } over IPv${fam#-} (or ssh to it failed); no port result would mean anything"
    return
  fi
  if [ -z "$addr" ]; then bad "exposure: could not determine the host's $what to check"; return; fi
  for port in 22 8006 111 3128; do
    rc=0
    # shellcheck disable=SC2029 # the command is built on the client on purpose
    out="$(ssh "${SSH_OPTS[@]}" "$EXTERNAL_FROM" "nc $fam -v -z -w 5 $addr $port 2>&1" 2>&1)" || rc=$?
    if [ "$rc" = 0 ]; then
      bad "exposure: port $port on the host's $what is reachable from $EXTERNAL_FROM"
    elif [ "$rc" = 1 ] && printf '%s' "$out" | grep -qE '^nc: connect to .* port [0-9]+ \(tcp\) (timed out|failed: Connection refused)'; then
      ok "exposure: port $port on the host's $what is closed from outside"
      if [ "$port" = 22 ]; then closed22=1; fi
    else
      bad "exposure: port $port check was inconclusive (rc=$rc)" "$(printf '%s' "${out//$addr/<host>}" | head -n1 | head -c 200)"
    fi
  done
  if [ "$closed22" = 1 ]; then
    ok "exposure control: nc itself reported a timeout or refusal on 22 (not an ssh or resolution error)"
  else
    bad "exposure control: nc's own result for port 22 was not a timeout or refusal"
  fi
}

# crash_service <role> <container> <check cmd>: SIGKILL the container's main
# process (a crash; `docker kill` is a manual stop that restart policies respect),
# then expect Docker to bring it back.
crash_service() {
  local role=$1 container=$2 check=$3 before after pid
  before="$(vm_ssh "$role" "docker inspect -f '{{.RestartCount}}' $container" 2>/dev/null || echo 0)"
  pid="$(vm_ssh "$role" "docker inspect -f '{{.State.Pid}}' $container" 2>/dev/null || echo 0)"
  if ! [ "$pid" -gt 0 ] 2>/dev/null; then bad "recovery: $container is not running (pid ${pid:-none}), nothing to crash"; return; fi
  if ! vm_ssh "$role" "sudo kill -9 $pid" >/dev/null 2>&1; then bad "recovery: could not kill $container's process"; return; fi
  sleep 30
  expect "recovery: $container answers after its process was killed" vm_ssh "$role" "$check"
  after="$(vm_ssh "$role" "docker inspect -f '{{.RestartCount}}' $container" 2>/dev/null || echo 0)"
  if [ "$after" -gt "$before" ] 2>/dev/null; then ok "recovery: $container restart count rose ($before -> $after)"; else bad "recovery: $container restart count did not rise ($before -> $after)"; fi
}

# verify_foreign_guests <ids> [when]: each guest that ran before still runs.
verify_foreign_guests() {
  local id
  for id in $1; do
    expect "pre-existing guest $id still running${2:+ $2}" on_host "qm status $id | grep -q running"
  done
}

# --recovery: kills each service, then reboots the host. Ask Shane before running.
# verify_recovery <ids of the guests that ran before provision>
verify_recovery() {
  if host_has_role fetcher; then
    crash_service fetcher the-greatest-fetcher-1 "curl -fsS 127.0.0.1:8081/health"
  fi
  if host_has_role ol && vm_ssh ol "test -f /srv/ol-data/current-version"; then
    crash_service ol the-greatest-api-1 "curl -fsS 127.0.0.1:8080/version"
  fi
  if host_has_role worldcat && vm_ssh worldcat "test -f /srv/wc-data/current-version"; then
    crash_service worldcat the-greatest-worldcat-1 "curl -fsS 127.0.0.1:8082/version"
  fi
  if host_has_role wikidata && vm_ssh wikidata "test -f /srv/wd-data/current-version"; then
    crash_service wikidata the-greatest-wikidata-1 "curl -fsS 127.0.0.1:8083/version"
  fi
  log "rebooting the host"
  on_host "systemctl reboot" || true
  sleep 60
  local _ back=0
  for _ in $(seq 1 60); do if on_host true 2>/dev/null; then back=1; break; fi; sleep 10; done
  if [ "$back" = 0 ]; then bad "recovery: the host did not come back within the wait"; return; fi
  sleep 120
  verify_host
  verify_vms
  verify_egress
  # A host reboot is the one thing here that touches them: they must come back.
  verify_foreign_guests "$1" "after the reboot"
}

verify_all() {
  export VERIFY=1 # converge, but do not upgrade packages: verify changes nothing
  # Guests provision did not create are never touched: note what runs now.
  local preexisting
  preexisting="$(running_foreign_vmids)" || die "could not list the host's VMs"
  verify_host
  verify_vms
  verify_egress
  verify_pgverify_egress
  verify_idempotent
  verify_foreign_guests "$preexisting"
  if [ -n "$EXTERNAL_FROM" ]; then verify_external; fi
  if [ "$RECOVERY" = 1 ]; then verify_recovery "$preexisting"; fi
  if [ "$VERIFY_FAILURES" = 0 ]; then log "verify: all passed"; else die "verify: $VERIFY_FAILURES failed"; fi
}
