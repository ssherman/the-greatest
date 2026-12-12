# Second Home Server Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `deployment/home-server/provision` manages two Proxmox hosts (`mini`, `ultra`) from one copy of the code, and the page fetcher and Open Library move to `ultra`.

**Architecture:** A required `--host <name>` selects a committed settings file (`hosts/<name>.env`: roles, quirks, size overrides) and that host's suffixed keys in the one SOPS file. Everything that is a fixed list today (roles, VMIDs, firewall files, verify checks, tunnel switch) follows the selected host's role list. Part A is one pull request of code, tests and docs; Part B is the rollout, run by Shane, with one small pull request per service move.

**Tech Stack:** bash, shellcheck, the stub-based shell tests in `deployment/home-server/test/` (`helpers.sh`: `new_sandbox`, `stub`, `called`, `check`, `finish`), SOPS, Proxmox VE 9 (`qm`, `pve-firewall`), Cloudflare Tunnel.

**Spec:** `docs/superpowers/specs/2026-12-07-second-home-server-design.md`. Read it first; this plan does not repeat its reasons.

## Global Constraints

- The repo is public: no house IP addresses, tokens, ping URLs or SSH targets in any committed file, test fixtures included (use `192.0.2.x`, `203.0.113.x`, `hc.test`).
- `--host` is required in every mode. No default host, no fallback from a suffixed secret to an unsuffixed one.
- A role is listed in exactly one `hosts/*.env`, always.
- Provision never reboots a host and never destroys a VM.
- VMIDs do not change: `ol` 110, `fetcher` 120, `worldcat` 130, `pgverify` 140, `wikidata` 150. VM 101 (MusicBrainz) is never started, changed or stopped by this plan; it has its own spec.
- Memory ballooning stays off. The ARC cap default stays 6 GiB (`6442450944`).
- `mini` must behave exactly as today after Part A, except for the key-only SSH drop-in.
- Run from the repo root: `deployment/home-server/test/run.sh` (shellcheck plus every `*_test.sh`). It must pass, with no new shellcheck disables beyond the kinds already used. The CI job allows 15 minutes; new tests use no real timers.
- Every test overrides `on_host`/`vm_ssh` or stubs `ssh` and `sops`; nothing in the suite reaches a host. Stubs that wrap a real tool call it with `command -p` (see `helpers.sh`).
- Commit on branch `worktree-second-home-server`. Never commit to `main`; do not push or open a pull request without asking Shane.
- Claude Code's auto mode refuses to run `provision` against a host. Every `provision` run in Part B is Shane's, typed with `!`.

## Review Focus

1. **Stale unsuffixed secrets.** `--host ultra` while `secrets/home-server.env` still has a bare `PVE_HOST` (the Mini) must die before any SSH, not converge the Mini. Pinned in Task 1 (`t_select_host_secrets_refuses_unsuffixed`).
2. **A host with no roles.** `ultra` is baselined with `ROLES=` empty; converge and `--verify` must not look for an `ol` or `fetcher` VM, and must not read the house's public IPv4 it has no file to put in. Pinned in Tasks 2 and 3 (`t_managed_roles_follow_host`, `t_firewall_files_follow_roles`, `t_verify_vms_skips_absent_roles`).
3. **The old VM left behind by a move.** After `fetcher` leaves `mini`'s list, VM 120 still runs there. Provision must leave its `120.fw` in place, send it nothing, and still assert it is running. Pinned in Tasks 2 and 3 (`t_foreign_vmids_follow_host`, `t_firewall_files_follow_roles`).
4. **The legacy tunnel flag.** `mini` has `/etc/the-greatest-home-server/tunnels-enabled` today. After the first run its four tunnel roles must still be on, and a role created later must start off. Pinned in Task 4 (`t_legacy_flag_migrates`, `t_new_role_starts_off`).
5. **A mistyped or misplaced role on the tunnel switch.** `--enable-tunnels fetcher` on a host without `fetcher`, or with a blank token, must die before any state changes. Pinned in Task 4 (`t_enable_refuses`).

---

## File structure

| File | Responsibility |
|---|---|
| `deployment/home-server/hosts/mini.env`, `hosts/ultra.env` (create) | Per-host settings: roles, quirks, size overrides. No secrets, no addresses. |
| `deployment/home-server/lib/hosts.sh` (create) | Parse a host file, pick the host's secrets, answer "does this host have role/quirk X". |
| `deployment/home-server/lib/common.sh` (modify) | `load_secrets` stops requiring `PVE_HOST`; foreign VMIDs and tunnel state follow the host. |
| `deployment/home-server/lib/vm.sh` (modify) | Roles and sizes follow the host; per-role tunnel switch; quiet standby env. |
| `deployment/home-server/lib/host.sh` (modify) | `converge_host`; SSH drop-in; Thunderbolt quirk; offload gated by quirk; log-only setting; firewall file list. |
| `deployment/home-server/lib/verify.sh` (modify) | Every check class follows the host's roles, quirks and settings. |
| `deployment/home-server/host/ssh/10-key-only.conf`, `host/modprobe/blacklist-thunderbolt.conf` (create) | The two files already on `ultra` by hand, byte for byte. |
| `deployment/home-server/provision` (modify) | `--host`, optional role on the tunnel flags, `converge_host`. |
| `deployment/home-server/test/hosts_test.sh` (create) | Host files, host selection, roles and sizes. |
| `deployment/home-server/test/provision_test.sh`, `test/render_test.sh` (modify) | Firewall, verify, tunnels, quirks, standby env. |
| `docs/features/home-server.md` (modify) | Two hosts, `--host`, quirks, per-role tunnels, moving a service. |

`test/run.sh` picks up `lib/*.sh` and `test/*_test.sh` by glob; no change needed there.

---

# Part A: the code (one pull request)

### Task 1: Host files, host selection and per-host secrets

**Files:**
- Create: `deployment/home-server/hosts/mini.env`, `deployment/home-server/hosts/ultra.env`, `deployment/home-server/lib/hosts.sh`, `deployment/home-server/test/hosts_test.sh`
- Modify: `deployment/home-server/provision`, `deployment/home-server/lib/common.sh` (`load_secrets`), `deployment/home-server/test/provision_test.sh` (`t_provision_rejects_bad_ref`)

**Interfaces:**
- Produces, all in `lib/hosts.sh`:
  - `KNOWN_ROLES=(fetcher ol worldcat wikidata pgverify)`, `KNOWN_QUIRKS=(nic_offload_off thunderbolt_blacklist)`
  - `PER_HOST_KEYS=(PVE_HOST PVE_LAN_IPV4 PVE_LAN_GATEWAY4 PVE_LAN_DNS VM_STORAGE DATA_STORAGE IMAGE_STORAGE ARC_MAX_BYTES HC_NIC_WATCHDOG)`
  - `valid_host_name <name>`: true for `^[a-z][a-z0-9-]*$`
  - `load_host <name>`: parses `$HS_DIR/hosts/<name>.env` (parsed like `load_secrets`, never sourced) and exports `HOST_NAME`, `HOST_ROLES` (space-separated, file order), `HOST_QUIRKS`, `HOST_NIC_WATCHDOG_LOG_ONLY` (`0` or `1`, default `0`), and `HOST_<ROLE>_CORES` / `HOST_<ROLE>_MEM` for each override present. Dies, naming the file, on: no such file, a key other than `ROLES`, `QUIRKS`, `NIC_WATCHDOG_LOG_ONLY`, `<ROLE>_CORES`, `<ROLE>_MEM`; a role not in `KNOWN_ROLES`; a quirk not in `KNOWN_QUIRKS`; a size that is not digits; `NIC_WATCHDOG_LOG_ONLY` other than `0` or `1`.
  - `select_host_secrets`: needs `HOST_NAME` and a loaded secrets environment. Suffix is `HOST_NAME` upper-cased with `-` as `_`. For each key in `PER_HOST_KEYS`: dies with `rename <KEY> to <KEY>_<SUFFIX> in secrets/home-server.env` if the bare key is set; otherwise exports `<KEY>` from `<KEY>_<SUFFIX>` when that is non-empty and leaves it unset when not. Then dies with `PVE_HOST_<SUFFIX> is not set in secrets/home-server.env` if `PVE_HOST` is empty.
  - `host_has_role <role>`, `host_has_quirk <quirk>`: exit status only.

Initial host files (exact contents):

```
# deployment/home-server/hosts/mini.env
# The HP Elite Mini. Roles this host runs, in start order; see docs/features/home-server.md.
ROLES=fetcher ol worldcat wikidata pgverify
QUIRKS=nic_offload_off
```

```
# deployment/home-server/hosts/ultra.env
# The Minisforum MS-02 Ultra. No roles until the first service moves here.
ROLES=
QUIRKS=thunderbolt_blacklist
NIC_WATCHDOG_LOG_ONLY=1
FETCHER_CORES=8
FETCHER_MEM=16384
```

- [ ] **Step 1: Write the failing tests** in `test/hosts_test.sh` (same header and sourcing as `provision_test.sh`, plus `lib/hosts.sh`; ends with `finish`):

```bash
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
  (HS_DIR="$SANDBOX"; load_host ../x) 2>/dev/null && return 1
  for body in $'PVE_HOST=pve\n' $'ROLES=ol nope\n' $'QUIRKS=nope\n' $'FETCHER_MEM=16g\n' $'NOPE_CORES=2\n' \
    $'NIC_WATCHDOG_LOG_ONLY=yes\n' $'ROLES=$(id)\n'; do
    host_file x "$body"; (HS_DIR="$SANDBOX"; load_host x) 2>/dev/null && return 1
  done
  return 0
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
  [ "$rc" = 1 ] && grep -q 'rename PVE_HOST to PVE_HOST_ULTRA' <<<"$out"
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
  out="$("$HS_DIR/provision" --verify 2>&1)" || rc=$?
  [ "$rc" = 1 ] && grep -q 'needs --host' <<<"$out" && ! called '^sops' && ! called '^ssh' || return 1
  rc=0; out="$("$HS_DIR/provision" --host nope 2>&1)" || rc=$?
  [ "$rc" = 1 ] && grep -q "hosts/nope.env" <<<"$out" && ! called '^sops' && ! called '^ssh'
}
# The committed host files.
t_repo_hosts_load() { local f; for f in "$HS_DIR"/hosts/*.env; do (load_host "$(basename "$f" .env)") >/dev/null || return 1; done; }
t_each_role_on_one_host() {
  local role n
  for role in "${KNOWN_ROLES[@]}"; do
    n="$(for f in "$HS_DIR"/hosts/*.env; do (load_host "$(basename "$f" .env)"; host_has_role "$role" && echo x); done | wc -l)"
    [ "$n" = 1 ] || { echo "$role is on $n hosts"; return 1; }
  done
}
t_hosts_hold_no_addresses() { ! grep -qE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+|://|TOKEN' "$HS_DIR"/hosts/*.env; }
```

  Register each with `check "<what it proves>" <function>`.

- [ ] **Step 2: Run to see them fail**

Run: `deployment/home-server/test/hosts_test.sh`
Expected: FAIL (`lib/hosts.sh` does not exist).

- [ ] **Step 3: Implement `lib/hosts.sh` and the two host files** as specified under Interfaces.

- [ ] **Step 4: Wire `provision`.** Parse `--host <name>`. Before `load_secrets`: die `provision needs --host <name> (one of: <the hosts/*.env base names>)` when absent; `valid_host_name` and `load_host` otherwise. After `load_secrets`: `select_host_secrets`. Source `lib/hosts.sh` after `lib/common.sh`. Remove the `PVE_HOST` check from `load_secrets` (it moves to `select_host_secrets`). Rewrite the header comment and the `--help` line range so every example names a host, e.g. `provision --host mini --verify`. In `provision_test.sh`, `t_provision_rejects_bad_ref` passes `--host mini`.

- [ ] **Step 5: Run the suite**

Run: `deployment/home-server/test/run.sh`
Expected: `all passed` for every file, shellcheck clean.

- [ ] **Step 6: Commit** (`git add deployment/home-server && git commit -m "home-server: provision takes --host and per-host settings"`)

### Task 2: Roles, VMIDs and sizes follow the host

**Files:**
- Modify: `deployment/home-server/lib/vm.sh` (`vm_spec`, `managed_roles`, `rebuild_vm`), `deployment/home-server/lib/common.sh` (`running_foreign_vmids`)
- Test: `deployment/home-server/test/hosts_test.sh`, `deployment/home-server/test/render_test.sh` (`t_vm_spec_sizes` keeps passing with no overrides set)

**Interfaces:**
- Consumes: `HOST_ROLES`, `HOST_<ROLE>_CORES`, `HOST_<ROLE>_MEM`, `host_has_role` (Task 1).
- Produces:
  - `managed_roles`: the roles in `HOST_ROLES`, in that order, one per line; `pgverify` only when `pgverify_enabled`.
  - `role_vmid <role>`: prints the role's VMID.
  - `vm_spec <role>`: as today, then `CORES` and `MEM` replaced by `HOST_<ROLE>_CORES` / `HOST_<ROLE>_MEM` when set.
  - `running_foreign_vmids`: running VMIDs other than those of every role in `HOST_ROLES` (`pgverify` included whether or not it is enabled, as VM 140 is skipped today).
  - `rebuild_vm <role>`: dies with `<role> is not one of <HOST_NAME>'s roles` before any `on_host` call when `! host_has_role`.

- [ ] **Step 1: Write the failing tests** in `test/hosts_test.sh`:

```bash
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
  (HOST_FETCHER_CORES=8 HOST_FETCHER_MEM=16384; vm_spec fetcher && [ "$CORES $MEM $VMID" = '8 16384 120' ] &&
    vm_spec ol && [ "$CORES $MEM" = '12 24576' ]) &&
    (unset HOST_FETCHER_CORES HOST_FETCHER_MEM; vm_spec fetcher && [ "$CORES $MEM" = '4 6144' ])
}
t_rebuild_refuses_other_hosts_role() {
  local out rc=0
  out="$( (HOST_NAME=ultra HOST_ROLES=ol; on_host() { echo "on_host $*"; }; rebuild_vm fetcher) 2>&1)" || rc=$?
  [ "$rc" = 1 ] && grep -q "fetcher is not one of ultra's roles" <<<"$out" && ! grep -q '^on_host' <<<"$out"
}
```

- [ ] **Step 2: Run to see them fail** (`deployment/home-server/test/hosts_test.sh`; expected FAIL on the four new checks).
- [ ] **Step 3: Implement** the Interfaces above. Update the `rebuild` usage text and `vm_spec`'s unknown-role message to stop listing roles as if every host had them.
- [ ] **Step 4: Run the suite** (`deployment/home-server/test/run.sh`; expected all passed).
- [ ] **Step 5: Commit** (`home-server: roles, VMIDs and sizes follow the selected host`)

### Task 3: Firewall files and `--verify` follow the host's roles

**Files:**
- Modify: `deployment/home-server/lib/host.sh` (`converge_host_firewall`), `deployment/home-server/lib/verify.sh` (`verify_vms`, `verify_egress`, `verify_pgverify_egress`, `verify_recovery`, `verify_all`)
- Test: `deployment/home-server/test/provision_test.sh`

**Interfaces:**
- Consumes: `HOST_ROLES`, `host_has_role`, `managed_roles`, `role_vmid` (Tasks 1 and 2).
- Produces:
  - `firewall_pairs`: prints one `<file>:<destination>` per line: `host.fw:/etc/pve/local/host.fw` first, then `<vmid>.fw:/etc/pve/firewall/<vmid>.fw` for each role in `HOST_ROLES` (file order; `pgverify` included whether or not enabled), then `cluster.fw:/etc/pve/firewall/cluster.fw` last. `converge_host_firewall` renders and writes exactly these. It reads the house's public IPv4 only when `fetcher` or `pgverify` is in `HOST_ROLES`. It never removes a `.fw` file.
  - `lan_control_role`: prints the first of `managed_roles` that is `ol`, `worldcat` or `wikidata` (the roles on `vmbr0`); prints nothing when there is none.
  - `egress_control <host> <port>`: the positive control for a blocked-egress probe: `tcp_from_vm "$(lan_control_role)" …` when there is a control role, else `on_host "timeout 5 bash -c '</dev/tcp/<host>/<port>'"`.
  - `verify_vms`: the per-service lines (`recommender-train.timer`, `wikidata-refresh.timer`, `/health`, `/version`, the `pgverify` block) run only for roles the host has. With no roles it prints `SKIP  this host runs no managed VMs`.
  - `verify_egress`: runs only when `host_has_role fetcher`. Uses `egress_control` wherever it uses `tcp_from_vm ol` today, and the `<control VM>:22` target only when `lan_control_role` is non-empty. Messages name the control used.
  - `verify_pgverify_egress`: the `<control VM>:22` target only when `lan_control_role` is non-empty; the "fetcher cannot reach pgverify" probe only when `host_has_role fetcher`.
  - `verify_recovery`: crashes only the services of roles the host has.

- [ ] **Step 1: Write the failing tests** in `test/provision_test.sh`:

```bash
t_firewall_files_follow_roles() {
  [ "$(HOST_ROLES='ol fetcher'; firewall_pairs | xargs)" = \
    'host.fw:/etc/pve/local/host.fw 110.fw:/etc/pve/firewall/110.fw 120.fw:/etc/pve/firewall/120.fw cluster.fw:/etc/pve/firewall/cluster.fw' ] &&
    [ "$(HOST_ROLES=''; firewall_pairs | xargs)" = 'host.fw:/etc/pve/local/host.fw cluster.fw:/etc/pve/firewall/cluster.fw' ] &&
    ! (HOST_ROLES='worldcat wikidata pgverify'; firewall_pairs) | grep -q '120.fw'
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
  out="$(HOST_ROLES=''; vm_ssh() { echo "vm_ssh $*"; return 1; }; on_host() { return 1; }; verify_vms)"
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
```

- [ ] **Step 2: Run to see them fail** (`deployment/home-server/test/provision_test.sh`).
- [ ] **Step 3: Implement** the Interfaces above. `t_firewall_dies_without_house_ip` (existing) sets `HOST_ROLES=fetcher` so it still exercises the die.
- [ ] **Step 4: Run the suite** (expected all passed).
- [ ] **Step 5: Commit** (`home-server: firewall files and verify follow the host's roles`)

### Task 4: Tunnels per role, and a quiet standby

**Files:**
- Modify: `deployment/home-server/lib/common.sh` (`load_host_state`), `deployment/home-server/lib/vm.sh` (`render_vm_env`, `enable_tunnels`, `disable_tunnels`), `deployment/home-server/provision` (flag parsing), `deployment/home-server/lib/verify.sh` (`verify_vms`)
- Test: `deployment/home-server/test/provision_test.sh`, `deployment/home-server/test/render_test.sh`

**Interfaces:**
- Consumes: `HOST_ROLES`, `host_has_role`, `managed_roles` (Tasks 1 and 2).
- Produces:
  - Host state: one file per role with its tunnel on, `$HOST_STATE/tunnel-enabled.<role>`. The old `$HOST_STATE/tunnels-enabled` is no longer read after migration.
  - `tunnel_roles`: the roles in `HOST_ROLES` other than `pgverify`, one per line.
  - `load_host_state [ref]`: as today for the ref. If `$HOST_STATE/tunnels-enabled` exists: create `tunnel-enabled.<role>` for every `tunnel_roles` role, then remove it (one `on_host` command, so a dropped connection cannot leave neither). Then export `TUNNEL_ROLES_ON`, the space-separated roles whose file exists. The global `TUNNELS_ENABLED` is gone.
  - `role_tunnel_on <role>`: exit status, from `TUNNEL_ROLES_ON`.
  - `enable_tunnels [role]` / `disable_tunnels [role]`: with a role, act on that role only; without, on every `tunnel_roles` role. Enabling dies, before touching any state, when the role is not one of the host's, is `pgverify`, or its token (`<ROLE>_TUNNEL_TOKEN`, role upper-cased) is blank; the message names the role and the key. Each acted-on role gets `write_snippet` and `push_vm_env`, as today.
  - `render_vm_env <role> <out>`: `TUNNELS_ENABLED` is `1` or `0` from `role_tunnel_on`. For a role other than `pgverify` whose tunnel is off, `HC_HEARTBEAT`, `HC_DEPLOY`, `HC_REFRESH`, `HC_RECOMMENDER` and the four `RECOMMENDATIONS_R2_*` values are rendered blank; the key set and `TUNNEL_TOKEN` are unchanged. `pgverify` is unchanged.
  - `provision --enable-tunnels [role]`, `--disable-tunnels [role]`: the next argument is the role when it exists and does not start with `-`.
  - `verify_vms` prints `NOTE  <role>: tunnel is off (standby: no pings, no publishing)` for each such role.

- [ ] **Step 1: Write the failing tests.** In `test/provision_test.sh`, with host state in the sandbox:

```bash
# state_host: on_host runs its command locally against a sandbox HOST_STATE.
state_host() { new_sandbox; HOST_STATE="$SANDBOX/hs"; mkdir -p "$HOST_STATE"; on_host() { bash -c "$*"; }; }
t_legacy_flag_migrates() {
  (state_host; : >"$HOST_STATE/tunnels-enabled"; HOST_ROLES='fetcher ol worldcat wikidata pgverify'
    load_host_state "" || exit 1
    [ "$TUNNEL_ROLES_ON" = 'fetcher ol worldcat wikidata' ] && [ ! -e "$HOST_STATE/tunnels-enabled" ] &&
      [ ! -e "$HOST_STATE/tunnel-enabled.pgverify" ] && [ -e "$HOST_STATE/tunnel-enabled.ol" ])
}
t_new_role_starts_off() {
  (state_host; : >"$HOST_STATE/tunnel-enabled.ol"; HOST_ROLES='ol fetcher'
    load_host_state "" && role_tunnel_on ol && ! role_tunnel_on fetcher)
}
t_enable_one_role() {
  (state_host; : >"$HOST_STATE/tunnel-enabled.ol"; HOST_ROLES='ol fetcher' FETCHER_TUNNEL_TOKEN=t OL_TUNNEL_TOKEN=t
    write_snippet() { echo "snippet $1" >>"$SANDBOX/acts"; }; push_vm_env() { echo "push $1" >>"$SANDBOX/acts"; }
    load_host_state "" && enable_tunnels fetcher || exit 1
    [ -e "$HOST_STATE/tunnel-enabled.fetcher" ] && role_tunnel_on fetcher &&
      [ "$(xargs <"$SANDBOX/acts")" = 'snippet fetcher push fetcher' ])
}
t_disable_one_role() {
  (state_host; : >"$HOST_STATE/tunnel-enabled.ol"; : >"$HOST_STATE/tunnel-enabled.fetcher"; HOST_ROLES='ol fetcher'
    write_snippet() { :; }; push_vm_env() { echo "push $1" >>"$SANDBOX/acts"; }
    load_host_state "" && disable_tunnels fetcher || exit 1
    [ ! -e "$HOST_STATE/tunnel-enabled.fetcher" ] && [ -e "$HOST_STATE/tunnel-enabled.ol" ] && ! role_tunnel_on fetcher &&
      [ "$(xargs <"$SANDBOX/acts")" = 'push fetcher' ])
}
t_enable_refuses() {
  local role out rc
  for role in worldcat pgverify fetcher; do # not this host's; never has a tunnel; token blank
    rc=0
    out="$( (state_host; HOST_NAME=ultra HOST_ROLES='ol fetcher pgverify' OL_TUNNEL_TOKEN=t; unset FETCHER_TUNNEL_TOKEN
      write_snippet() { echo acted; }; push_vm_env() { echo acted; }
      load_host_state "" && enable_tunnels "$role"; ls "$HOST_STATE") 2>&1)" || rc=$?
    [ "$rc" = 1 ] && grep -q "$role" <<<"$out" && ! grep -q 'acted\|tunnel-enabled' <<<"$out" || return 1
  done
  grep -q 'FETCHER_TUNNEL_TOKEN' <<<"$out"
}
```

  In `test/render_test.sh`, the file-level setup exports `TUNNEL_ROLES_ON='ol fetcher worldcat wikidata'` in place of `TUNNELS_ENABLED=0`, existing expectations of `TUNNELS_ENABLED=0` for those roles become `1`, and add:

```bash
t_standby_env_is_quiet() {
  local env
  env="$(TUNNEL_ROLES_ON=''; render_vm_env ol "$SANDBOX/standby.env" && cat "$SANDBOX/standby.env")" || return 1
  for line in TUNNELS_ENABLED=0 TUNNEL_TOKEN=ol-token HC_HEARTBEAT= HC_DEPLOY= HC_REFRESH= HC_RECOMMENDER= \
    RECOMMENDATIONS_R2_ENDPOINT= RECOMMENDATIONS_R2_ACCESS_KEY= RECOMMENDATIONS_R2_SECRET_KEY= RECOMMENDATIONS_R2_BUCKET=; do
    grep -qxF -- "$line" <<<"$env" || return 1
  done
  env="$(TUNNEL_ROLES_ON=''; render_vm_env pgverify "$SANDBOX/pgv.env" && cat "$SANDBOX/pgv.env")" || return 1
  grep -qx 'HC_PGVERIFY=https://hc.test/pgv-verified' <<<"$env"
}
```

- [ ] **Step 2: Run to see them fail** (both test files).
- [ ] **Step 3: Implement** the Interfaces above.
- [ ] **Step 4: Run the suite** (expected all passed).
- [ ] **Step 5: Commit** (`home-server: tunnels switch per role; a copy with its tunnel off stays quiet`)

### Task 5: Host baseline steps and quirks

**Files:**
- Create: `deployment/home-server/host/ssh/10-key-only.conf`, `deployment/home-server/host/modprobe/blacklist-thunderbolt.conf`
- Modify: `deployment/home-server/lib/host.sh` (`converge_host`, `converge_host_ssh`, `converge_host_thunderbolt`, `converge_host_nic`, `converge_host_watchdog`), `deployment/home-server/lib/verify.sh` (`verify_host`, `verify_host_nic`, `verify_idempotent`), `deployment/home-server/provision`
- Test: `deployment/home-server/test/provision_test.sh`

The two files, byte for byte what is on `ultra` already, so the first run there changes nothing:

```
# Key-only SSH. The root password still works at the console and in the web UI.
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
```

```
# MS-02 Ultra: the idle Thunderbolt 5 controller (root port 0000:80:1b.4) floods
# AER ACSViol errors on 7.0.x kernels while its driver is loaded. This server
# does not use Thunderbolt. See minisforum-docs/MS-02-Ultra issue #10.
blacklist thunderbolt
blacklist thunderbolt_net
```

**Interfaces:**
- Consumes: `host_has_quirk`, `HOST_NIC_WATCHDOG_LOG_ONLY` (Task 1); `put_host`, `note_change`, `network_change`, `bridge_nic` (existing).
- Produces:
  - `converge_host`: runs, in order, `converge_host_dns`, `converge_host_packages`, `converge_host_ssh`, `converge_host_thunderbolt`, `converge_host_network`, `converge_host_nic`, `converge_host_firewall`, `converge_host_watchdog`. `provision`'s converge mode and `verify_idempotent` both call it in place of their own lists.
  - `converge_host_ssh` (every host): `put_host` the drop-in to `/etc/ssh/sshd_config.d/10-key-only.conf`. When that recorded a change: `sshd -t`, and on failure remove the file and die with `sshd rejected 10-key-only.conf; removed it`; on success `systemctl reload ssh`.
  - `converge_host_thunderbolt`: returns at once without `host_has_quirk thunderbolt_blacklist`. Otherwise `put_host` to `/etc/modprobe.d/blacklist-thunderbolt.conf`; when that changed, `update-initramfs -u -k all` and `note_change "initramfs rebuilt for the Thunderbolt blacklist"`. Then, if `/sys/module/thunderbolt` exists, `modprobe -r thunderbolt_net thunderbolt` and `note_change "thunderbolt unloaded"`; if the unload fails, `log` that a reboot is needed (never die, never reboot).
  - `converge_host_nic`: always finds and exports `NIC`. The stanza requirement, the offload line and the runtime `ethtool -K` run only with `host_has_quirk nic_offload_off`.
  - `converge_host_watchdog`: as today, then makes `$HOST_STATE/nic-watchdog-log-only` exist when `HOST_NIC_WATCHDOG_LOG_ONLY=1` and not exist when `0`, with a `note_change` each way (`nic-watchdog log-only on` / `off`).
  - `verify_host` adds: `host: SSH refuses password logins` (`sshd -T | grep -qx 'passwordauthentication no'`); with the Thunderbolt quirk, `host: thunderbolt blacklist file in place` (`host_file_matches`), `host: thunderbolt is not loaded` and `host: no AER errors on the Thunderbolt port` (`TOTAL_ERR_NONFATAL` is `0` in `/sys/bus/pci/devices/0000:80:1b.4/aer_dev_nonfatal`).
  - `verify_host_nic`: the three offload lines only with the `nic_offload_off` quirk. The log-only line: with the setting `0`, today's check; with `1`, expect the file to exist and print `NOTE  host: nic-watchdog is in log-only mode (hosts/<HOST_NAME>.env)`.

- [ ] **Step 1: Write the failing tests** in `test/provision_test.sh`. `calls` below collects every `on_host` command line:

```bash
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
    converge_host_nic && echo "NIC=$NIC")" || return 1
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
```

  The existing offload and watchdog tests set `HOST_QUIRKS=nic_offload_off` and `HOST_NIC_WATCHDOG_LOG_ONLY=0` so they keep exercising the Mini's path.

- [ ] **Step 2: Run to see them fail.**
- [ ] **Step 3: Implement** the Interfaces above.
- [ ] **Step 4: Run the suite** (expected all passed).
- [ ] **Step 5: Commit** (`home-server: key-only SSH, the Thunderbolt quirk, and per-host watchdog settings`)

### Task 6: The runbook

**Files:**
- Modify: `docs/features/home-server.md`

- [ ] **Step 1: Rewrite the sections the change touches.** Keep the document's voice; no house addresses, tokens or ping URLs. Required content:
  - **What it is / Layout:** two hosts. `mini` as described today; `ultra`: Minisforum MS-02 Ultra, Core Ultra 9 285HX (24 cores), 62 GiB usable, one 2 TB NVMe (`rpool`, `local-zfs`), SSH alias `pve-ultra`, management port `nic0` (Intel I226, `igc`), the Realtek 10G port and the E810 ports unused and why, no global IPv6. The VM table gains a Host column filled from `hosts/*.env` as committed.
  - **Running provision:** every example is `deployment/home-server/provision --host <mini|ultra> [mode]`. The mode table gains the optional role on `--enable-tunnels` / `--disable-tunnels` and says a role whose tunnel is off sends no pings and publishes nothing. `--verify` text: the log-only line and the offload lines are per host.
  - **Secrets table:** the nine per-host keys carry a host suffix (`PVE_HOST_MINI`, `PVE_HOST_ULTRA`, …; list all nine), a bare one is refused, and the rest are shared.
  - **New section "Host settings":** the keys of `hosts/<name>.env`, and each quirk: what it does, which host has it, why. For `thunderbolt_blacklist` include the symptom, the counters file to read after a kernel upgrade, and that `pci=noaer` is not used.
  - **New section "Moving a service to the other host":** the six steps from the spec's "Moving a service", with the exact commands: the pull request moving the role between the two host files; `provision --host <new>`; the checks (for `fetcher`, `/health` plus one real fetch, with the request taken from `docs/features/page-fetcher-service.md`; for `ol`, `/version` plus one `/resolve`, taken from `docs/features/open-library-data-service.md`); `provision --host <new> --enable-tunnels <role>`; on the old host `qm shutdown <vmid>` then `qm set <vmid> --onboot 0`; a week later `qm destroy <vmid> --purge`. State that steps 4 and 5 are done minutes apart and away from 04:00 UTC, how to roll back, and that a plain `provision` on a host upgrades its packages while `--verify` does not.
  - **Hung network card / Rollout:** `ultra` runs the watchdog in log-only mode by setting, and going to enforcing is a change to `hosts/ultra.env` after a week of clean logs.
  - **Done once by hand:** for `ultra`: the unattended install, the router reservation, the BIOS power-on setting, the healthchecks.io check for its watchdog.

- [ ] **Step 2: Check it against the code.** Every flag, key name, file path and quirk name in the document exists in the branch (`grep` each one).
- [ ] **Step 3: Commit** (`docs: the home server is two hosts`)

### Task 7: Secrets, proof on both hosts, and the pull request

Shane's steps are marked. Nothing here is merged until both hosts have been proven from the branch (the runbook's NIC-watchdog rollout set that precedent; the VMs keep tracking `main`, which this change does not affect).

**Until the pull request is merged, run `provision` only from this worktree.** The main checkout and any other worktree still hold the old script and an old secrets file that reaches the Mini. The old script knows nothing of `--host` or per-role tunnels. The legacy tunnel flag is kept on the Mini so such a run leaves the four tunnels on, but it is still the wrong tool: merge soon after the proofs below, and after merging do not run `provision` from a checkout that predates it.

Provision now checks which machine it reached before it changes anything: the `address` line of `vmbr0` in the host's `/etc/network/interfaces` must equal `PVE_LAN_IPV4_<HOST>` exactly, CIDR suffix included. A mismatch dies with "is not <host>"; fix the secret, not the host.

- [ ] **Step 1 (Shane): edit the secrets** in the worktree with `sops secrets/home-server.env`. Rename `PVE_HOST`, `PVE_LAN_IPV4`, `PVE_LAN_GATEWAY4`, `VM_STORAGE`, `DATA_STORAGE`, `IMAGE_STORAGE` by adding `_MINI`. Add `PVE_HOST_ULTRA=pve-ultra`, `PVE_LAN_IPV4_ULTRA` (the address with `/24`, as `vmbr0` has it), `PVE_LAN_GATEWAY4_ULTRA`, `VM_STORAGE_ULTRA=local-zfs`, `DATA_STORAGE_ULTRA=local-zfs`, `IMAGE_STORAGE_ULTRA=local`, and `HC_NIC_WATCHDOG_ULTRA` once the healthchecks.io check exists (blank until then is fine). If the file also holds a bare `PVE_LAN_DNS`, `ARC_MAX_BYTES` or `HC_NIC_WATCHDOG` (it did not on 2026-12-07), give it the `_MINI` suffix too: provision refuses any of the nine per-host keys without one. Commit the file.
- [ ] **Step 2 (Shane): prove `mini` is unchanged.** `! deployment/home-server/provision --host mini --verify`, twice. The first run is expected to fail on exactly two lines, `host: SSH refuses password logins` (checked before the drop-in is written) and `a second provision changed: /etc/ssh/sshd_config.d/10-key-only.conf`; the second must end `verify: all passed`. `--verify` is used because a plain converge would also apply the Mini's pending package upgrades, which is a separate decision.
- [ ] **Step 3: confirm key-only SSH on the Mini.** `ssh -o PreferredAuthentications=password -o PubkeyAuthentication=no -o BatchMode=yes pve-mini true` must print `Permission denied (publickey)`, and `ssh pve-mini true` must succeed.
- [ ] **Step 4 (Shane): baseline `ultra`.** `! deployment/home-server/provision --host ultra`. If it stops asking for a reboot (a newer kernel was installed), reboot `ultra` (`ssh pve-ultra systemctl reboot`; it runs nothing) and run it again. Then `! deployment/home-server/provision --host ultra --verify` must end `verify: all passed`, with the `NOTE` line for log-only mode and zero AER errors.
- [ ] **Step 5 (Shane): recovery check on `ultra`.** `! deployment/home-server/provision --host ultra --verify --recovery`. It reboots the host; expected `verify: all passed` afterwards.
- [ ] **Step 6: open the pull request** once Shane says to. Body: what changed, the proof from steps 2 to 5, and the two behaviour changes (`--host` is required; a role with its tunnel off sends no pings). Shane merges.

---

# Part B: the rollout (after Part A is merged)

Each task starts only when the one before has run cleanly for a day, and each is Shane's to run. One pull request per move; do not stack them.

### Task 8: Move the page fetcher

- [ ] **Step 1:** pull request: remove `fetcher` from `ROLES` in `hosts/mini.env`, add it to `ROLES` in `hosts/ultra.env`. CI's `t_each_role_on_one_host` passes. Merge.
- [ ] **Step 2 (Shane):** `! deployment/home-server/provision --host ultra`. It creates VM 120 (8 cores, 16 GB) on `vmbr1` with its tunnel off. Expected: `created VM 120 (fetcher)`.
- [ ] **Step 3 (Shane):** `! deployment/home-server/provision --host ultra --verify`: `fetcher: /health answers`, every egress line PASS (the host is the positive control until `ol` arrives), `NOTE  fetcher: tunnel is off`. Then one real fetch, as the runbook's move section gives it.
- [ ] **Step 4 (Shane), outside 03:00 to 06:00 UTC (the VMs' timers):** `! deployment/home-server/provision --host ultra --enable-tunnels fetcher`, then at once `ssh pve-mini 'qm shutdown 120 && qm set 120 --onboot 0'`.
- [ ] **Step 5:** from production, one fetch through `page-fetcher.thegreatestbooks.org` succeeds (the admin MCP `fetch_page` tool is the quickest check), and healthchecks.io shows the fetcher heartbeat arriving.
- [ ] **Step 6 (Shane):** `! deployment/home-server/provision --host mini --verify` ends `verify: all passed` with VM 120 no longer checked.
- [ ] **Rollback, any time before Task 11:** `ssh pve-mini 'qm set 120 --onboot 1 && qm start 120'`, then `! deployment/home-server/provision --host ultra --disable-tunnels fetcher`. To stay rolled back, revert the Step 1 pull request, merge it, and run `! deployment/home-server/provision --host mini --verify`.

### Task 9: Move Open Library

- [ ] **Step 1:** pull request moving `ol` from `hosts/mini.env` to `hosts/ultra.env` (in `ultra`, `ROLES=fetcher ol`). Merge.
- [ ] **Step 2 (Shane):** `! deployment/home-server/provision --host ultra`. It creates VM 110 with a 300 GB data disk on `local-zfs`, tunnel off. Its first `ol-refresh` builds the data from the dump; this takes hours. Watch with `journalctl -u ol-refresh` on the VM.
- [ ] **Step 3:** when `/srv/ol-data/current-version` exists: `! deployment/home-server/provision --host ultra --verify` shows `ol: /version answers`; then one `/resolve`, as the runbook gives it. If the build fails twice, copy `/srv/ol-data/versions` and `current-version` from the Mini's VM 110 instead (runbook, "Re-sorting a served version" has the file layout) and `touch /var/lib/the-greatest/force-deploy`.
- [ ] **Step 4 (Shane), outside 03:00 to 06:00 UTC (the VMs' timers):** `! deployment/home-server/provision --host ultra --enable-tunnels ol`, then at once `ssh pve-mini 'qm shutdown 110 && qm set 110 --onboot 0'`.
- [ ] **Step 5:** from production, `/version` through `ol-api.thegreatestbooks.org` answers with the new host's dump date; the `ol` heartbeat arrives.
- [ ] **Step 6 (Shane):** `--verify` on both hosts ends `verify: all passed`. On `mini` there is no fetcher any more, so the fetcher egress checks are skipped there; the restore check's egress lines use `worldcat`'s address as one of their targets (the first LAN role in `mini`'s `ROLES`).
- [ ] **Rollback, any time before Task 11:** start VM 110 on the Mini with `onboot` back on, then `--disable-tunnels ol` on `ultra`. To stay rolled back, revert the Step 1 pull request, merge it, and run `--verify` on `mini`.

### Task 10: Give Wikidata room on the Mini

- [ ] **Step 1:** pull request: `WIKIDATA_MEM=16384` in `hosts/mini.env`; the API service's `mem_limit: 1g` becomes `2g` in `deployment/home-server/compose.wikidata.yml`; `compose_config_test.sh` and the runbook's Wikidata paragraph updated to match. Merge. The VM picks the compose change up by itself within 15 minutes.
- [ ] **Step 2 (Shane):** apply the VM size without a full converge, as on 2026-12-01: `ssh pve-mini 'qm set 150 --memory 16384'`, then restart VM 150 outside its build (`ssh pve-mini 'qm shutdown 150 && qm start 150'`). Host arithmetic: 28 GB of running VMs, the 6 GiB ARC and the stopped 24 GB `ol` fallback come to 58 of 62 GiB.
- [ ] **Step 3 (Shane):** `! deployment/home-server/provision --host mini --verify` ends `verify: all passed` (no drift on VM 150).
- [ ] **Step 4:** the next day, no `Killed process` lines for the Wikidata API in the VM's journal.

### Task 11: Close out

- [ ] **Step 1 (Shane), a week after each move with no trouble:** `ssh pve-mini 'qm destroy 120 --purge'`, and separately `ssh pve-mini 'qm destroy 110 --purge'`. The second also frees `ol`'s 300 GB data disk on `rpool2`. Look at `qm config <vmid>` first.
- [ ] **Step 2 (Shane):** after each destroy, remove that role's leftover tunnel flag on the Mini: `ssh pve-mini rm -f /etc/the-greatest-home-server/tunnel-enabled.fetcher` (and `.ol`). It was kept until now because it is what keeps the tunnel on in a rollback. `qm destroy --purge` removes the VM's `/etc/pve/firewall/<vmid>.fw` itself; confirm with `ssh pve-mini ls /etc/pve/firewall/`. Then `--verify` on `mini`.
- [ ] **Step 2b (Shane):** after each destroy, remove the VM's cloud-init snippets from the Mini; they hold its tunnel token, ping URLs and, for `ol`, the R2 keys: `ssh pve-mini rm -f /var/lib/vz/snippets/fetcher-user-data.yaml /var/lib/vz/snippets/fetcher-meta-data.yaml` (and the two `ol-` files).
- [ ] **Step 2c (Shane):** once no checkout of the repository from before this change remains (main is merged, old worktrees are gone), remove the legacy flag: `ssh pve-mini rm -f /etc/the-greatest-home-server/tunnels-enabled`. The `tunnels-migrated` marker stays.
- [ ] **Step 3:** write the short design for the fetcher-capacity follow-up (spec, "First follow-up").
- [ ] **Step 4:** brainstorm the MusicBrainz spec (spec, "Second follow-up"). VM 101 stays stopped and untouched until then.
