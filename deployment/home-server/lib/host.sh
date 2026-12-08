# deployment/home-server/lib/host.sh
# shellcheck shell=bash
# shellcheck disable=SC2034 # UPGRADED is read by provision, which sources this file
# The Proxmox host (spec §4): packages, network, firewall.

# converge_host_zfs: cap ZFS's cache (the ARC) on a host that runs ZFS, so it
# cannot crowd out the VMs (spec §12). A host without ZFS is left alone.
# The default is 6 GiB, lowered from 8 GiB on 2026-11-30 to make room for VM 120
# going from 4 to 6 GB: the host has 62 GB, running VMs take 54 GB (balloon off),
# and 54 GB + 6 GiB ARC = 60 of 62 GB in the worst case.
converge_host_zfs() {
  local rc=0
  on_host "[ -d /sys/module/zfs ]" || rc=$?
  [ "$rc" != 255 ] || die "lost the host while checking for ZFS"
  [ "$rc" = 0 ] || return 0
  local arc="${ARC_MAX_BYTES:-6442450944}" tmp file_changed=0
  [[ "$arc" =~ ^[0-9]+$ ]] || die "ARC_MAX_BYTES must be a number of bytes, got '$arc'"
  new_tmpdir tmp
  printf 'options zfs zfs_arc_max=%s\n' "$arc" >"$tmp/zfs.conf"
  host_file_matches "$tmp/zfs.conf" /etc/modprobe.d/zfs.conf || file_changed=1
  put_host "$tmp/zfs.conf" /etc/modprobe.d/zfs.conf
  if [ "$(on_host "cat /sys/module/zfs/parameters/zfs_arc_max")" != "$arc" ]; then
    on_host "echo $arc > /sys/module/zfs/parameters/zfs_arc_max" || die "could not set zfs_arc_max at runtime"
    note_change "zfs_arc_max set to $arc"
  fi
  # A root-on-ZFS host loads the module from the initramfs, which carries
  # modprobe.d. Also rebuild when an earlier failed rebuild left it without the file.
  if [ "$(on_host "findmnt -no FSTYPE /")" = zfs ]; then
    [ "$(on_host "lsinitramfs /boot/initrd.img-\$(uname -r) 2>/dev/null | grep -c etc/modprobe.d/zfs.conf || true")" -gt 0 ] || file_changed=1
  fi
  if [ "$file_changed" = 1 ] && [ "$(on_host "findmnt -no FSTYPE /")" = zfs ]; then
    on_host "update-initramfs -u -k all >/dev/null 2>&1" || die "update-initramfs failed after capping the ZFS ARC"
    note_change "initramfs rebuilt for the ARC cap"
  fi
}

# host_dns_search <pvesh dns json> <desired ip>: prints the search domain to
# pass to `pvesh set` when dns1 must change, and nothing when it already matches.
# pvesh requires --search, so the existing one is kept; home.arpa if it has none.
host_dns_search() {
  local json="$1" want="$2" have search
  have="$(printf '%s' "$json" | jq -r '.dns1 // ""')" || return 1
  [ "$have" != "$want" ] || return 0
  search="$(printf '%s' "$json" | jq -r '.search // ""')" || return 1
  printf '%s\n' "${search:-home.arpa}"
}

# converge_host_dns: point the host's resolver at the LAN router. A host moved
# from an old network keeps its old nameserver and apt cannot resolve anything.
# PVE_LAN_DNS is optional (secrets/home-server.env); it defaults to PVE_LAN_GATEWAY4.
converge_host_dns() {
  local want="${PVE_LAN_DNS:-${PVE_LAN_GATEWAY4:-}}" json search
  [ -n "$want" ] || die "set PVE_LAN_DNS or PVE_LAN_GATEWAY4 in secrets/home-server.env"
  json="$(on_host "pvesh get /nodes/localhost/dns --output-format json")" || die "could not read the host's DNS settings"
  search="$(host_dns_search "$json" "$want")" || die "could not parse the host's DNS settings"
  if [ -n "$search" ]; then
    on_host "pvesh set /nodes/localhost/dns --dns1 '$want' --search '$search'" || die "could not set host DNS to $want"
    note_change "host DNS -> $want"
  fi
  on_host "getent hosts download.proxmox.com >/dev/null" ||
    die "DNS set to $want but download.proxmox.com still doesn't resolve"
}

converge_host_packages() {
  put_host "$HS_DIR/host/sbin/confirm-or-revert" /usr/local/sbin/confirm-or-revert 0755

  # The enterprise repos need a subscription; with none, apt update fails.
  # Chosen by content, not name: the no-subscription ceph repo must stay on.
  local f
  for f in $(on_host "grep -l enterprise.proxmox.com /etc/apt/sources.list.d/*.sources 2>/dev/null || true"); do
    if ! on_host "grep -q '^Enabled: no' '$f'"; then
      on_host "echo 'Enabled: no' >> '$f'"
      note_change "disabled $(basename "$f")"
    fi
  done
  put_host "$HS_DIR/host/apt/proxmox.sources" /etc/apt/sources.list.d/proxmox.sources
  put_host "$HS_DIR/host/apt/20auto-upgrades" /etc/apt/apt.conf.d/20auto-upgrades
  put_host "$HS_DIR/host/apt/52unattended-upgrades-home-server" /etc/apt/apt.conf.d/52unattended-upgrades-home-server

  on_host "apt-get update -q >/dev/null" || die "apt-get update failed on the host"
  if ! on_host "dpkg -s jq unattended-upgrades ethtool >/dev/null 2>&1"; then
    on_host "DEBIAN_FRONTEND=noninteractive apt-get install -y -q jq unattended-upgrades ethtool >/dev/null"
    note_change "installed jq unattended-upgrades ethtool"
  fi
  if [ "${VERIFY:-0}" = 1 ]; then
    log "skipping upgrade under --verify"
  else
    local pending
    # No pipefail on the far side: capture first so a failing apt is not a zero.
    # shellcheck disable=SC2016 # the remote shell expands these
    pending="$(on_host 'out="$(apt-get -s full-upgrade)" || exit 1; printf "%s\n" "$out" | grep -c "^Inst" || true')" ||
      die "apt-get -s full-upgrade failed on the host"
    if [ "$pending" != 0 ]; then
      log "upgrading $pending host package(s)"
      # A transient unit, so an SSH drop cannot SIGHUP dpkg mid-upgrade.
      on_host "systemd-run --wait --pipe --quiet --collect --unit=provision-upgrade env DEBIAN_FRONTEND=noninteractive apt-get -y -q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold full-upgrade >/dev/null" ||
        die "apt-get full-upgrade failed on the host"
      UPGRADED="$pending" # reported, but not a "change" for the idempotence check
    fi
  fi

  # Nothing here uses NFS.
  # shellcheck disable=SC2016 # the remote shell expands these
  if ! on_host 'for u in rpcbind.socket rpcbind.service; do [ "$(systemctl is-enabled $u 2>/dev/null)" = masked ] || exit 1; done'; then
    on_host "systemctl mask --now rpcbind.socket rpcbind.service >/dev/null 2>&1"
    note_change "masked rpcbind"
  fi

  # Custom cloud-init user-data lives in snippets on `local`.
  # (`pvesm config` does not exist on PVE 9, so read storage.cfg.)
  if ! on_host "awk '/^dir: local\$/{f=1;next} /^[a-z]+:/{f=0} f && /content/' /etc/pve/storage.cfg | grep -q snippets"; then
    on_host "pvesm set local --content iso,vztmpl,backup,import,snippets"
    note_change "snippets on local storage"
  fi
  on_host "mkdir -p $HOST_STATE"
  converge_host_zfs

  local running newest
  running="$(on_host "uname -r")"
  newest="$(on_host "ls /boot/vmlinuz-* | sed 's|/boot/vmlinuz-||' | sort -V | tail -1")"
  if [ "$running" != "$newest" ]; then
    log "NOTE: kernel $newest is installed but $running is running; provision never reboots the host"
  fi
}

# reboot_needed_reason <zfs-module-version> <zfs-userland-line> <running-kernel> <newest-kernel>:
# prints why the host must be rebooted before any guest is created or changed;
# prints nothing when it need not be. The module version is empty without ZFS.
reboot_needed_reason() {
  local mod=$1 user=${2#zfs-} running=$3 newest=$4 why=""
  if [ -n "$mod" ] && [ "$mod" != "$user" ]; then why="the loaded ZFS module is $mod but the installed ZFS userland is $user"; fi
  if [ "$running" != "$newest" ]; then
    why="${why:+$why, and }the running kernel is $running but $newest is installed"
  fi
  [ -z "$why" ] || printf '%s: reboot the host (guests with onboot come back by themselves), then re-run provision\n' "$why"
}

host_reboot_reason() {
  local mod="" user="" running newest
  if on_host "[ -d /sys/module/zfs ]"; then
    mod="$(on_host "cat /sys/module/zfs/version")" || return 1
    user="$(on_host "zfs version | head -1")" || return 1
  fi
  running="$(on_host "uname -r")" || return 1
  newest="$(on_host "ls /boot/vmlinuz-* | sed 's|/boot/vmlinuz-||' | sort -V | tail -1")" || return 1
  reboot_needed_reason "$mod" "$user" "$running" "$newest"
}

# host_reboot_current: for --verify, a FAIL line instead of a die.
host_reboot_current() {
  local why
  why="$(host_reboot_reason)" || { echo "could not read the host's ZFS and kernel versions"; return 1; }
  [ -z "$why" ] || { echo "$why"; return 1; }
}

# require_host_ready_for_vms: gates VM creation and changes (never the host
# steps before it). provision never reboots; creating zvols on a stale module
# is the thing being avoided. Under --verify it is a FAIL line elsewhere.
require_host_ready_for_vms() {
  [ "${VERIFY:-0}" != 1 ] || return 0
  local why
  why="$(host_reboot_reason)" || die "could not read the host's ZFS and kernel versions"
  [ -z "$why" ] || die "$why"
}

# network_change <description> <function>: run a change that could cut this
# session off. A revert is armed first; only a successful reconnect confirms it.
network_change() {
  local what=$1 mutate=$2
  on_host "cp -a /etc/network/interfaces /root/interfaces.provision-bak &&
    rm -rf /root/interfaces.d.provision-bak && cp -a /etc/network/interfaces.d /root/interfaces.d.provision-bak"
  on_host "confirm-or-revert arm network 120 'cp -a /root/interfaces.provision-bak /etc/network/interfaces;
    rm -rf /etc/network/interfaces.d; cp -a /root/interfaces.d.provision-bak /etc/network/interfaces.d; ifreload -a'"
  "$mutate"
  # Detached: ifreload may drop this very connection.
  on_host "rm -f /run/provision-ifreload.rc; systemd-run --quiet --collect --unit=provision-ifreload /bin/sh -c 'ifreload -a; echo \$? > /run/provision-ifreload.rc'" || true
  sleep 15
  if on_host true; then
    if [ "$(on_host "cat /run/provision-ifreload.rc 2>/dev/null" || true)" = 0 ]; then
      on_host "confirm-or-revert confirm network"
      note_change "$what"
    else
      log "ifreload did not report success after: $what; leaving the revert armed"
      sleep 130
      die "'$what' was reverted: ifreload failed or did not finish"
    fi
  else
    log "lost the host after: $what; waiting for the automatic revert"
    sleep 130
    if on_host true; then die "'$what' cut off SSH and was reverted"; fi
    die "host unreachable even after the revert; use the console"
  fi
}

add_vmbr0_ipv4() {
  on_host "sed -i '/^iface vmbr0 inet6 /i iface vmbr0 inet static\n\taddress $PVE_LAN_IPV4\n\tgateway $PVE_LAN_GATEWAY4\n' /etc/network/interfaces &&
    grep -q '^iface vmbr0 inet static' /etc/network/interfaces"
}
# ifupdown2 reads interfaces.d only through a `source` line; some installs lack it.
interfaces_has_source() { on_host "grep -qE '^source(-directory)?[[:space:]]+/etc/network/interfaces.d' /etc/network/interfaces"; }
write_vmbr1() {
  if ! interfaces_has_source; then
    on_host "printf '\nsource /etc/network/interfaces.d/*\n' >> /etc/network/interfaces" || return 1
  fi
  on_host "mkdir -p /etc/network/interfaces.d && cat > /etc/network/interfaces.d/vmbr1" <"$HS_DIR/host/network/vmbr1"
}

# The vmbr1 post-up rules must exist exactly once; a duplicate means a reload
# re-added them.
assert_nat_rules_single() {
  local nat ct
  nat="$(on_host "iptables -t nat -S POSTROUTING | grep -c -- '-s 10.20.0.0/24 -o vmbr0 -j MASQUERADE' || true")"
  ct="$(on_host "iptables -t raw -S PREROUTING | grep -c -- '-i fwbr+ -j CT --zone 1' || true")"
  [ "$nat" = 1 ] || die "expected one MASQUERADE rule for 10.20.0.0/24, found $nat"
  [ "$ct" = 1 ] || die "expected one raw CT zone rule, found $ct"
}

# host_vmbr0_ipv4: the `address` of the host's `iface vmbr0 inet ...` stanza in /etc/network/interfaces, as
# written there (CIDR form). Prints nothing when there is no such stanza; fails when the host cannot be read.
host_vmbr0_ipv4() {
  on_host "awk '/^iface vmbr0 inet /{f=1;next} /^iface|^auto|^source/{f=0} f && \$1==\"address\" {print \$2}' /etc/network/interfaces"
}

# assert_host_identity: dies unless the machine SSH reached is the host that was named. An SSH alias or a
# PVE_HOST_<HOST> that points at the other box would otherwise have provision act on the wrong server. It
# runs before anything is changed, and prints neither address: a die message is logged.
assert_host_identity() {
  local suffix have
  suffix="${HOST_NAME:-}"
  suffix="${suffix^^}"
  suffix="${suffix//-/_}"
  [ -n "${PVE_LAN_IPV4:-}" ] || die "set PVE_LAN_IPV4_$suffix in secrets/home-server.env"
  have="$(host_vmbr0_ipv4)" || die "could not read /etc/network/interfaces on the host to check which host it is"
  if [ -z "$have" ]; then
    log "identity check skipped: vmbr0 has no static IPv4 yet"
    return 0
  fi
  [ "$have" = "$PVE_LAN_IPV4" ] ||
    die "${PVE_HOST:-the host} is not ${HOST_NAME:-}: its vmbr0 address does not match PVE_LAN_IPV4_$suffix; nothing was changed"
}

converge_host_network() {
  # GitHub and ghcr.io have no IPv6, so the host and guests need IPv4 (spec §1).
  # Static, not DHCP: ifupdown2 treats an interface with an `inet dhcp` stanza as
  # wholly dhcp (dhcp.py:191 starts `dhclient -6`; address.py:1565 skips static
  # addresses), which drops vmbr0's static IPv6.
  if [ -z "${PVE_LAN_IPV4:-}" ] || [ -z "${PVE_LAN_GATEWAY4:-}" ]; then
    die "PVE_LAN_IPV4 and PVE_LAN_GATEWAY4 must be set in secrets/home-server.env"
  fi
  if ! on_host "grep -q '^iface vmbr0 inet ' /etc/network/interfaces"; then
    network_change "vmbr0 gains static IPv4 $PVE_LAN_IPV4" add_vmbr0_ipv4
  else
    local have
    have="$(host_vmbr0_ipv4)" || die "could not read /etc/network/interfaces on the host"
    [ "$have" = "$PVE_LAN_IPV4" ] || die "vmbr0 has IPv4 ${have:-<none>}, secrets say $PVE_LAN_IPV4; fix by hand"
  fi
  if ! host_file_matches "$HS_DIR/host/network/vmbr1" /etc/network/interfaces.d/vmbr1 || ! interfaces_has_source; then
    network_change "vmbr1 private NAT bridge" write_vmbr1
  fi

  assert_nat_rules_single

  LAN_IPV4_CIDR="$(on_host "ip -4 -o route show dev vmbr0 proto kernel scope link | awk '{print \$1}' | head -1")"
  LAN_IPV6_PREFIX="$(on_host "ip -6 -o route show dev vmbr0 proto kernel | awk '\$1 !~ /^fe80/ {print \$1}' | head -1")"
  [ -n "$LAN_IPV4_CIDR" ] || die "vmbr0 has no IPv4 route; is the static inet stanza for PVE_LAN_IPV4 present in /etc/network/interfaces?"
  [ -n "$LAN_IPV6_PREFIX" ] || log "vmbr0 has no global IPv6 prefix; the firewall sets will be IPv4 only"
  export LAN_IPV4_CIDR LAN_IPV6_PREFIX

  [ "$(on_host "sysctl -n net.ipv4.ip_forward")" = 1 ] || die "ip_forward is off; vmbr1's post-up did not run"
  [ "$(on_host "sysctl -n net.ipv6.conf.all.forwarding")" = 0 ] || die "IPv6 forwarding is on; the fetcher must have no IPv6 path"
}

# bridge_nic: stdin is /etc/network/interfaces; prints vmbr0's one bridge-ports
# value. Fails on none or several: the watchdog must not guess which card to reset.
bridge_nic() {
  local ports
  ports="$(awk '/^iface /{f = ($2 == "vmbr0")} f && $1 == "bridge-ports" {for (i = 2; i <= NF; i++) print $i}')"
  [ -n "$ports" ] && [ "$(printf '%s\n' "$ports" | wc -l)" = 1 ] || return 1
  printf '%s\n' "$ports"
}

# offload_line <nic>: the interfaces(5) line that keeps TSO and GSO off, which
# the host's Intel card needs to avoid hanging under load.
offload_line() { printf 'post-up /usr/sbin/ethtool -K %s tso off gso off\n' "$1"; }

# nic_stanza_has_offload <nic>: stdin is /etc/network/interfaces.
nic_stanza_has_offload() {
  local want
  want="$(offload_line "$1")"
  awk -v nic="$1" -v want="$want" '
    /^(iface|auto|allow-|source|mapping)/ {f = ($1 == "iface" && $2 == nic && $3 == "inet" && $4 == "manual"); next}
    f {line = $0; sub(/^[ \t]+/, "", line); sub(/[ \t]+$/, "", line); if (line == want) found = 1}
    END {exit !found}'
}

# host_nic_has_offload <nic>: the same rule converge uses, read from the host.
# The read is captured first, so a failed read fails instead of passing.
host_nic_has_offload() {
  local file
  file="$(on_host "cat /etc/network/interfaces")" || return 1
  nic_stanza_has_offload "$1" <<<"$file"
}

# The mutate function for network_change; reads NIC.
add_offload_line() {
  local tab=$'\t' line
  line="$(offload_line "$NIC")"
  on_host "sed -i '/^iface $NIC inet manual\$/a\\${tab}$line' /etc/network/interfaces &&
    grep -qxF '${tab}$line' /etc/network/interfaces"
}

# converge_host_nic: finds the uplink card (sets and exports NIC; the watchdog needs it on every
# host). With the nic_offload_off quirk it also keeps TSO/GSO off for it in the interfaces file
# (survives a reboot) and on the running card.
converge_host_nic() {
  local file
  file="$(on_host "cat /etc/network/interfaces")" || die "could not read /etc/network/interfaces on the host"
  NIC="$(bridge_nic <<<"$file")" || die "could not find exactly one bridge-ports value under vmbr0 in /etc/network/interfaces"
  export NIC
  host_has_quirk nic_offload_off || return 0
  grep -qx "iface $NIC inet manual" <<<"$file" ||
    die "/etc/network/interfaces has no 'iface $NIC inet manual' stanza; add the offload line by hand"
  if ! nic_stanza_has_offload "$NIC" <<<"$file"; then
    network_change "TSO/GSO off for $NIC in /etc/network/interfaces" add_offload_line
  fi
  # The runtime setting needs no ifreload, so no revert window.
  local feat
  feat="$(on_host "ethtool -k $NIC")" || die "could not read the offload settings of $NIC"
  if grep -qE '^(tcp|generic)-segmentation-offload: on' <<<"$feat"; then
    on_host "/usr/sbin/ethtool -K $NIC tso off gso off" || die "could not turn TSO/GSO off on $NIC"
    note_change "TSO/GSO off on running $NIC"
  fi
}

# converge_host_ssh: key-only SSH on every host. The drop-in is checked with sshd -t before the
# running sshd reads it: a file sshd rejects is removed again, so a bad drop-in cannot lock the
# host out at the next reload or reboot. The root password still works at the console.
converge_host_ssh() {
  local before=${#CHANGES[@]}
  put_host "$HS_DIR/host/ssh/10-key-only.conf" /etc/ssh/sshd_config.d/10-key-only.conf
  [ "${#CHANGES[@]}" -gt "$before" ] || return 0
  if ! on_host "sshd -t"; then
    on_host "rm -f /etc/ssh/sshd_config.d/10-key-only.conf"
    die "sshd rejected 10-key-only.conf; removed it"
  fi
  on_host "systemctl reload ssh" || die "systemctl reload ssh failed on the host"
}

# converge_host_thunderbolt: the MS-02 Ultra's idle Thunderbolt controller floods the kernel log
# with AER errors while its driver is loaded, and this server uses no Thunderbolt. Only a host with
# the thunderbolt_blacklist quirk. Unloading the driver needs no reboot unless something holds it;
# then it is only logged, since provision never reboots.
converge_host_thunderbolt() {
  host_has_quirk thunderbolt_blacklist || return 0
  local before=${#CHANGES[@]}
  put_host "$HS_DIR/host/modprobe/blacklist-thunderbolt.conf" /etc/modprobe.d/blacklist-thunderbolt.conf
  if [ "${#CHANGES[@]}" -gt "$before" ]; then
    on_host "update-initramfs -u -k all >/dev/null 2>&1" || die "update-initramfs failed after blacklisting thunderbolt"
    note_change "initramfs rebuilt for the Thunderbolt blacklist"
  fi
  if on_host "[ -d /sys/module/thunderbolt ]"; then
    if on_host "modprobe -r thunderbolt_net thunderbolt"; then
      note_change "thunderbolt unloaded"
    else
      log "could not unload thunderbolt; reboot the host when convenient (provision never reboots)"
    fi
  fi
}

# converge_host_watchdog: needs NIC, which converge_host_nic sets. A host with
# HOST_NIC_WATCHDOG_LOG_ONLY=1 runs the watchdog without letting it reset the card.
converge_host_watchdog() {
  [ -n "${NIC:-}" ] || die "converge_host_watchdog needs NIC; run converge_host_nic first"
  put_host "$HS_DIR/host/sbin/nic-watchdog" /usr/local/sbin/nic-watchdog 0755
  local before=${#CHANGES[@]} tmp
  put_host "$HS_DIR/host/systemd/nic-watchdog.service" /etc/systemd/system/nic-watchdog.service
  put_host "$HS_DIR/host/systemd/nic-watchdog.timer" /etc/systemd/system/nic-watchdog.timer
  if [ "${#CHANGES[@]}" -gt "$before" ]; then
    on_host "systemctl daemon-reload" || die "systemctl daemon-reload failed on the host"
  fi
  # The env file may hold the ping URL: rendered only in a removed-on-exit temp dir.
  new_tmpdir tmp
  printf 'NIC=%s\nHC_NIC_WATCHDOG=%s\n' "$NIC" "${HC_NIC_WATCHDOG:-}" >"$tmp/nic-watchdog.env"
  put_host "$tmp/nic-watchdog.env" "$HOST_STATE/nic-watchdog.env" 0600
  # Log-only mode is a file the watchdog script reads; the host's setting decides whether it exists.
  # It is settled before the timer is enabled: a started timer may fire at once, and a log-only
  # host must never run its first check enforcing.
  local flag="$HOST_STATE/nic-watchdog-log-only"
  if [ "${HOST_NIC_WATCHDOG_LOG_ONLY:-0}" = 1 ]; then
    if [ "$(on_host "test -e $flag && echo yes || echo no")" != yes ]; then
      on_host "touch $flag" || die "could not create $flag"
      note_change "nic-watchdog log-only on"
    fi
  elif [ "$(on_host "test -e $flag && echo yes || echo no")" = yes ]; then
    on_host "rm -f $flag" || die "could not remove $flag"
    note_change "nic-watchdog log-only off"
  fi
  if ! on_host "systemctl is-enabled --quiet nic-watchdog.timer && systemctl is-active --quiet nic-watchdog.timer"; then
    on_host "systemctl enable --now nic-watchdog.timer >/dev/null 2>&1" || die "could not enable nic-watchdog.timer"
    note_change "nic-watchdog.timer enabled"
  fi
}

# render_cluster_fw <out>: the datacenter file with this house's LAN ranges.
render_cluster_fw() {
  # shellcheck disable=SC2016 # envsubst takes the variable list literally
  # With no IPv6 prefix the placeholder line is dropped, not rendered blank.
  { if [ -n "${LAN_IPV6_PREFIX:-}" ]; then cat; else grep -vxF '${LAN_IPV6_PREFIX}'; fi; } \
    <"$HS_DIR/host/firewall/cluster.fw.tmpl" |
    LAN_IPV4_CIDR="$LAN_IPV4_CIDR" LAN_IPV6_PREFIX="${LAN_IPV6_PREFIX:-}" \
      envsubst '${LAN_IPV4_CIDR} ${LAN_IPV6_PREFIX}' >"$1"
}

# pick_trace_ip: stdin is a Cloudflare /cdn-cgi/trace body; prints the ip= value
# only when it is a dotted IPv4 address. Callers must never print it.
pick_trace_ip() {
  sed -n 's/^ip=\([0-9]\{1,3\}\(\.[0-9]\{1,3\}\)\{3\}\)$/\1/p' | head -n1
}

# house_public_ipv4: the house's public IPv4, as Cloudflare sees the host.
# Fails rather than print nothing. Callers must never print it.
house_public_ipv4() {
  local ip
  ip="$(on_host "curl -4 -fsS --max-time 10 https://1.1.1.1/cdn-cgi/trace" | pick_trace_ip)" || true
  [ -n "$ip" ] || return 1
  printf '%s\n' "$ip"
}

# render_fetcher_fw <out> <house public IPv4>: VM 120's rules. The router
# hairpins the house's public address to its own admin pages, so the fetcher
# is kept off it like any private destination. An empty or malformed address
# fails: an empty set would block nothing.
render_fetcher_fw() {
  [[ "$2" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
  # shellcheck disable=SC2016 # envsubst takes the variable list literally
  HOUSE_PUBLIC_IPV4="$2" envsubst '${HOUSE_PUBLIC_IPV4}' <"$HS_DIR/host/firewall/120.fw.tmpl" >"$1"
}

# render_pgverify_fw <out> <house public IPv4>: VM 140's rules. It holds real user data, so nothing
# may reach it but SSH from the host (the jump for provision), and it may send nothing to a private
# destination or the house's own public address, like the fetcher. Everything else outbound is
# allowed: R2, healthchecks.io, Docker Hub and the Debian mirrors are all public HTTPS.
render_pgverify_fw() {
  [[ "$2" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
  # shellcheck disable=SC2016 # envsubst takes the variable list literally
  HOUSE_PUBLIC_IPV4="$2" envsubst '${HOUSE_PUBLIC_IPV4}' <"$HS_DIR/host/firewall/140.fw.tmpl" >"$1"
}

# firewall_pairs: one <file>:<destination> per line, in write order. The host's roles decide which VM
# files exist; a role whose VM was moved away is simply not listed, and its old file is never removed
# (provision destroys nothing). cluster.fw is last: it is the file that turns the firewall on.
firewall_pairs() {
  local role vmid
  echo "host.fw:/etc/pve/local/host.fw"
  # Ascending VMID, not roles-file order, so a host writes its files in the same order on every run.
  for role in ${HOST_ROLES:-}; do role_vmid "$role"; done | sort -n | while read -r vmid; do
    echo "$vmid.fw:/etc/pve/firewall/$vmid.fw"
  done
  echo "cluster.fw:/etc/pve/firewall/cluster.fw"
}

converge_host_firewall() {
  # The rendered files hold the host's /64 and the house's public IPv4; remove
  # them on any exit, die included.
  new_tmpdir FW_RENDERED
  render_cluster_fw "$FW_RENDERED/cluster.fw"
  cp "$HS_DIR/host/firewall/host.fw" "$FW_RENDERED/"
  # Re-read every run, so a new address from the ISP is picked up here (and
  # caught by --verify's egress probe until then). Only the vmbr1 roles use it,
  # so a host without them never asks.
  local house_ip="" role vmid
  if host_has_role fetcher || host_has_role pgverify; then
    house_ip="$(house_public_ipv4)" ||
      die "could not read the house's public IPv4 on the host (curl -4 https://1.1.1.1/cdn-cgi/trace); refusing to write 120.fw or 140.fw without it"
  fi
  for role in ${HOST_ROLES:-}; do
    vmid="$(role_vmid "$role")"
    case "$role" in
      fetcher) render_fetcher_fw "$FW_RENDERED/$vmid.fw" "$house_ip" || die "could not render $vmid.fw" ;;
      pgverify) render_pgverify_fw "$FW_RENDERED/$vmid.fw" "$house_ip" || die "could not render $vmid.fw" ;;
      *) cp "$HS_DIR/host/firewall/$vmid.fw" "$FW_RENDERED/" ;;
    esac
  done

  local pair stale=() pairs=()
  while IFS= read -r pair; do pairs+=("$pair"); done < <(firewall_pairs)
  for pair in "${pairs[@]}"; do
    host_file_matches "$FW_RENDERED/${pair%%:*}" "${pair#*:}" || stale+=("$pair")
  done
  # Matching files are not enough: a fired revert leaves them in place with the
  # firewall stopped. Then fall through and apply under a fresh revert.
  if [ "${#stale[@]}" = 0 ] && on_host "pve-firewall status | grep -q 'enabled/running'"; then
    return 0
  fi

  # The revert disables the datacenter firewall in cluster.fw before stopping
  # it, so a reboot afterwards comes up open rather than with the bad rules, and
  # the next run sees cluster.fw differ and rewrites it.
  on_host "confirm-or-revert arm firewall 120 \"sed -i 's/^enable: 1/enable: 0/' /etc/pve/firewall/cluster.fw; pve-firewall stop\""
  for pair in "${stale[@]}"; do put_host "$FW_RENDERED/${pair%%:*}" "${pair#*:}"; done
  # compile exits 0 on bad rules (it warns on stderr and skips them).
  local warnings
  warnings="$(on_host "pve-firewall compile 2>&1 >/dev/null")" || die "pve-firewall compile failed: $warnings"
  [ -z "$warnings" ] || die "pve-firewall rejected rules: $warnings"
  on_host "systemctl restart pve-firewall"
  sleep 15
  if on_host "pve-firewall status | grep -q 'enabled/running'"; then
    on_host "confirm-or-revert confirm firewall"
  else
    die "firewall did not come up; the armed revert stops it in under two minutes"
  fi
  # A pve-firewall restart must leave vmbr1's NAT and CT rules alone (spec §4).
  assert_nat_rules_single
}

# converge_host: every host-level step, in the order the run and --verify's idempotence check share.
converge_host() {
  converge_host_dns
  converge_host_packages
  converge_host_ssh
  converge_host_thunderbolt
  converge_host_network
  converge_host_nic
  converge_host_firewall
  converge_host_watchdog
}
