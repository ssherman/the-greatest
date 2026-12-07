# Second home server: two hosts, services split between them

Date: 2026-12-07. Status: design, awaiting approval.

## Why

The home server (the HP Elite Mini, `pve-mini`, `docs/features/home-server.md`) is full, not slow. A week of
its own history, read 2026-12-06:

- Host CPU averaged 21% busy (peak 89%). Host memory peaked at 57 of 62 GiB.
- Open Library (VM 110), Wikidata (VM 150) and the page fetcher (VM 120) each reached the whole of their
  memory allocation. The fetcher also ran all 4 of its cores flat out for about 50 of 167 hours.
- The failures seen so far are services hitting their own fixed limits: the fetcher's container limit
  (`docs/superpowers/specs/2026-11-30-page-fetcher-priority-and-memory-design.md`) and the Wikidata API's
  1 GB limit (OOM-killed about 5 times a day). There is no host memory left to raise them.
- MusicBrainz (VM 101) has been stopped since 2026-11-08 to make room for Wikidata.

Shane bought a second machine, a Minisforum MS-02 Ultra (Core Ultra 9 285HX, 24 cores, 64 GB, one 2 TB
NVMe), and wants **both servers running permanently with the services split between them**.

## What exists today (2026-12-07)

The new machine is installed and reachable as the SSH alias `pve-ultra`. Done by hand so far, none of it
captured in the repo yet:

- Proxmox VE 9.3 on ZFS (`rpool`, storage `local-zfs`), static LAN IPv4 on `vmbr0`, no global IPv6,
  interface names pinned by the installer (`nic0` to `nic4`). `vmbr0`'s port is `nic0`, the Intel I226
  2.5G card (`igc`).
- Key-only SSH: `/etc/ssh/sshd_config.d/10-key-only.conf` (`PasswordAuthentication no`,
  `KbdInteractiveAuthentication no`, `PermitRootLogin prohibit-password`).
- A fix for a known fault of this model: with nothing plugged in, the Thunderbolt 5 controller behind PCIe
  root port `0000:80:1b.4` floods AER `ACSViol` errors on 7.0.x kernels (129 errors in 20 s, measured).
  `/etc/modprobe.d/blacklist-thunderbolt.conf` blacklists `thunderbolt` and `thunderbolt_net`, the initramfs
  was rebuilt, and after a reboot the counters in `/sys/bus/pci/devices/0000:80:1b.4/aer_dev_nonfatal` read 0.
  Reference: minisforum-docs/MS-02-Ultra issue #10. `pci=noaer` is not used: it hides errors board-wide.
- The Realtek 10G port (`nic1`, `r8169`) is unused on purpose: Minisforum's known-issues page wants an
  out-of-tree driver for it. The two Intel E810 25G ports are unused.

`deployment/home-server/provision` has never run against it, so it has no managed firewall, no `vmbr1`, no
unattended upgrades, no NIC watchdog and no VMs.

`provision` today knows one host: `PVE_HOST`, `PVE_LAN_IPV4`, `PVE_LAN_GATEWAY4` and the storage names come
from `secrets/home-server.env`; the role list (`managed_roles`), the VM shapes (`vm_spec`), the "foreign
guest" VMIDs (`running_foreign_vmids`) and the firewall file list are fixed in `lib/`.

## Goals

1. `provision` manages either host, chosen on the command line, from one copy of the code.
2. The new host gets the same baseline as the Mini (DNS, apt sources and upgrades, `vmbr1`, firewall,
   unattended upgrades, NIC watchdog), plus its own hardware quirks, and passes `--verify`.
3. The page fetcher and Open Library run on the new host. Wikidata, WorldCat and the Postgres restore check
   run on the Mini, which keeps room for MusicBrainz (its own spec, below).
4. Moving a service never sends production traffic to a copy that has not been checked, and never leaves
   production without a working copy.
5. The runbook describes two hosts and how to move a service between them.

## The split

| Host | Roles | VM memory |
|---|---|---|
| `ultra` (24 cores, 62 GiB usable, 1.8 TB) | `ol` (110), `fetcher` (120) | 40 GB |
| `mini` (20 threads, 62 GiB usable, 1 TB + 4 TB) | `wikidata` (150), `worldcat` (130), `pgverify` (140) | 28 GB with Wikidata enlarged, leaving room for MusicBrainz's 16 GB |

Reasons: the two services that exhaust their CPU and memory get the faster chip; Wikidata's 400 GB data
disk and MusicBrainz's 1 TB disk already sit on the Mini's 4 TB pool, so neither is copied; both hosts keep
room for limits to be raised. VMIDs stay the same on both hosts (the hosts are not clustered, so there is no
clash).

## Non-goals

- A Proxmox cluster. Two nodes need a third vote, and without it one node being off makes the other refuse
  configuration changes.
- LXC containers instead of VMs. Considered at a friend's suggestion and declined: every service runs in
  Docker, which Proxmox does not support inside LXC; the fetcher (a browser loading untrusted pages) keeps
  a VM's isolation; and with two hosts memory is no longer the constraint that would justify the rewrite.
- Memory ballooning. It stays off, as on the Mini. Revisit only if memory is tight again at 128 GB.
- A new SSD or the 128 GB upgrade. Both fit later without a reinstall; this design does not depend on them.
- Raising the fetcher's browser count or container limit, or Open Library's cores, as part of the move. The
  move is like for like, so a problem after it has one cause to look for. Fetcher capacity is the first
  follow-up (below).
- MusicBrainz. VM 101 was built by hand, is not automated in any way, and its tunnel's network config is
  stale. Shane's decision (2026-12-07): it gets its own spec. This project does not start, change or
  repair it; it only leaves the Mini with the memory and the disk for it.
- Any Cloudflare change. Tunnels, Access and the edge rules are per service, not per host.

## Anti-goals

- Two long-lived copies of one service. A stale copy of a VM that still holds its tunnel token takes a share
  of production traffic, and one that still pings the service's healthchecks.io heartbeat hides an outage of
  the real one.
- A `provision` run that lands on the wrong host because of a default.
- Anything that needs someone at the console of either machine, apart from the manual steps listed below.

## Approaches

1. **One script, told which host to work on (chosen).** Per-host settings in the repo plus per-host
   secrets; everything else shared. Moving a service is a small, reviewable change. Cost: a careful rework
   of `provision`, `lib/` and the shell tests.
2. **A copy of `deployment/home-server` for the new host.** Fastest to write, but about 1,250 lines of
   shell and their tests would exist twice and drift.
3. **A Proxmox cluster.** One UI and live migration, but see non-goals.

Shane picked 1.

## Design

### Choosing the host

`provision --host mini|ultra [mode]`. `--host` is required and there is no default: every mode, including
`--verify` and `--help`'s examples, names its host. An unknown host dies before any SSH. Before it changes anything on the
host it reached, in every mode, provision compares that host's `vmbr0` address with the selected host's
`PVE_LAN_IPV4` and dies on a mismatch, so a wrong SSH alias cannot converge the other machine (added by
the final review). (My call: a
required flag over a default, because the costly mistake is converging the wrong machine.)

### Per-host settings

Each host has two sources of settings.

- **In the repo**, one small file per host (my suggestion: `deployment/home-server/hosts/<name>.env`,
  parsed like the secrets file, never sourced): the roles the host runs, any per-role size overrides, and
  its quirks (below). Nothing secret and no addresses: the repo is public.
- **In SOPS**, the values that are secret or name the house network: the SSH alias, the static LAN IPv4,
  gateway and DNS, the storage names (`VM_STORAGE`, `DATA_STORAGE`, `IMAGE_STORAGE`), the ZFS ARC cap and
  the host's NIC-watchdog ping URL. How they are keyed per host (a suffix, or one file per host) is the
  builder's choice; the service secrets (tunnel tokens, `HC_*` service URLs, `PGVERIFY_*`,
  `RECOMMENDATIONS_R2_*`) stay shared, because a service keeps them when it moves.

`ultra` uses `local-zfs` for VM and data disks and `local` for images. `mini` keeps its current values.

Everything that is fixed per host today follows the host's role list instead: `managed_roles`, the VMIDs
`running_foreign_vmids` skips, the firewall files written (only the files for that host's roles, plus
`host.fw` and `cluster.fw`), `--enable-tunnels`' "all tokens set" check, `--rebuild`'s accepted roles and
every `--verify` class (including which VM the egress checks compare against, which is `ol` today).
`pgverify` keeps its `PGVERIFY_ENABLED` switch on top of being in a host's list.

A role is listed on exactly one host, always, and a test asserts it. During a move the old copy keeps
running as a VM its host no longer manages (below); the repo never says a role is in two places.

### Host quirks

Each is a per-host on/off setting with a converge step and a `--verify` check.

- **`thunderbolt_blacklist`** (`ultra`): the modprobe file above, an initramfs rebuild when it changes, and
  the module not loaded. `--verify` checks the file, that `thunderbolt` is not loaded, and that
  `TOTAL_ERR_NONFATAL` for `0000:80:1b.4` is 0. Provision never reboots the host, so a change here reports
  that a reboot is needed, as the kernel note does today.
- **`nic_offload_off`** (`mini`): today's TSO/GSO-off line and runtime setting, which exist for the Mini's
  `e1000e` card. Not applied to `ultra`'s `igc` card. (My call.)
- **NIC watchdog** (both), with its own healthchecks.io check per host. Its hang-text trigger matches the
  Mini's `e1000e` message, which `igc` never prints, so on `ultra` only the gateway-ping path can fire.
  Log-only becomes a per-host setting: `--verify` passes with it set and says so, instead of failing as it
  does today. `ultra` is baselined, and takes its services, in log-only mode; a log-only watchdog cannot
  restart a healthy server. Switching `ultra` to enforcing is a later runbook step, after a week of clean
  logs, and Shane's decision. (My call.)
- **Key-only SSH** (both): the drop-in above becomes a converge step. Provision already connects only by
  key, so a run proves key login works before the file is written. This turns password SSH off on the Mini,
  which accepts it today. (My call; the root password still works at the console and the web UI.)

### Sizes

`vm_spec` keeps the shape of each role; a host may override cores and memory. Initial values:

- `ultra`: `ol` 12 cores, 24 GB (unchanged); `fetcher` 8 cores, 16 GB (from 4 cores, 6 GB). The fetcher
  container's own limit and browser count are unchanged by the move, so the extra VM memory is headroom
  for the follow-up below, which then needs no VM change. With both, `ultra` runs 40 GB of VMs plus the
  6 GiB ARC, of 62 GiB.
- `mini`: `wikidata` 16 GB (from 12 GB) and its API `mem_limit` raised in `compose.wikidata.yml` from 1 GB
  to 2 GB, once `ol` and `fetcher` have left. `worldcat` and `pgverify` unchanged.

Host arithmetic to keep true, on each host: VM memory plus the ARC cap stays under usable memory. On
`ultra` the ARC cap is 6 GiB, as on the Mini.

### Tunnels per role

Today the tunnels switch is one flag per host. A move needs it per role: a new copy must take no traffic
until someone turns its tunnel on, and turning one role's tunnel on or off must not touch the other roles
on that host. `--enable-tunnels` and `--disable-tunnels` therefore take an optional role; without one they
act on every role of the host, as now. How the per-role state is stored on the host is the builder's choice.

The old host-wide flag on the Mini is kept, never deleted: copies of `provision` from before this change
read a missing flag as "tunnels off" and would take all four services down. The per-role files are
created from it once, recorded by a marker file, and after that only they decide. The flag is removed by
hand once no older checkout remains (added by the final review).

A copy whose tunnel is off must also stay quiet. While a role's tunnel is off, its VM is sent blank `HC_*`
URLs and blank `RECOMMENDATIONS_R2_*` values: `hc_ping` does nothing with a blank URL and
`recommender-train` exits when the R2 values are unset. Turning the tunnel on pushes the real values. So a
copy nobody has checked cannot answer for the live one on healthchecks.io or publish to R2. This applies
to the roles that have a tunnel; `pgverify` has none and always gets its values. The cost: a first build
that fails on the new host raises no alert. That is accepted, because step 3 of a move is where it is
noticed. (My call.)

### Moving a service

The same steps for any role, written into the runbook. Cloudflare allows several connectors on one tunnel
and spreads requests across them, which is what makes the overlap possible.

1. One pull request moves the role from the old host's list to the new host's. After it merges,
   `provision --host <new>` creates the VM with its tunnel off and its alerts and R2 keys blank. The old VM
   keeps serving. Its host's provision now treats it as a guest it does not manage: never changed, its
   firewall file left in place, and asserted to be still running, as VM 101 is today.
2. Get its data in place. `fetcher` has none. `ol` builds its own from the dump through its normal first
   run (`ol-refresh` starts the API after the first build); that takes hours, needs no copying, and proves
   the build works on the new host. Fallback if the build fails: copy `/srv/ol-data/versions` (23 GB) and
   `current-version` from the old VM.
3. Check the new copy from inside the host: the API's `/version` (and for `ol` one `/resolve`), the
   fetcher's health endpoint and one real fetch, and `provision --host <new> --verify`.
4. Turn the new copy's tunnel on. Its real alert URLs and R2 keys arrive with it. Both copies now serve.
5. Stop the old VM (`qm shutdown`) and set its `onboot` off. That drops its connector. It stays on disk as
   the fallback.
6. After a week without trouble, Shane destroys the old VM by hand, then removes the old host's
   `/etc/the-greatest-home-server/tunnel-enabled.<role>` file. Provision never destroys a VM. The file
   stays until then because it is what keeps the tunnel on if the move is rolled back; left behind for
   good, it would let a later move back to that host bring a new copy up with its tunnel already on.
   Provision also clears such a file whenever it creates a VM that does not exist yet, so a VM it
   creates always starts with its tunnel off.

Steps 4 and 5 are done minutes apart and outside 03:00 to 06:00 UTC, when the VMs' timers run (`ol-refresh` 03:00, `recommender-train` and
`wikidata-refresh` 04:00, `reboot-if-required` 05:30), so the only overlap
is a few minutes in which both copies ping the same healthchecks.io URLs. One pull request per move; the
runbook says to merge first and run provision from `main`.

Rolling back before step 6: start the old VM, turn the new copy's tunnel off. To stay rolled back, revert
the move's pull request, merge it, and run `provision --host <old> --verify`: until then the old host's
provision treats the live copy as a guest it does not manage.

### Order of work

1. Two-host `provision`, with `mini` configured exactly as it runs today. Proof: `provision --host mini
   --verify` reports no changes beyond the new SSH drop-in.
2. Baseline `ultra`: `provision --host ultra`, then `--verify`, then `--verify --recovery` (it reboots the
   host; safe while it runs nothing).
3. Move `fetcher`.
4. Move `ol`.
5. Enlarge Wikidata on the Mini.

Steps 3 to 5 each wait for the one before to have run cleanly for at least a day. Step 5 fits beside the
stopped `ol` fallback: 28 GB of running VMs, the 6 GiB ARC and the 24 GB fallback come to 58 of 62 GiB.

### Second follow-up: MusicBrainz

Its own spec, after this project: bring MusicBrainz under the same automation as the other services (a
managed role on `mini`), instead of the hand-built VM 101. Constraint that spec inherits from this one:
while the stopped `ol` fallback is still on the Mini, a 16 GB MusicBrainz VM does not fit beside it, so
MusicBrainz starts only after the old `ol` VM has been destroyed.

### First follow-up: fetcher capacity

Shane's direction on approving this design (2026-12-07): the fetcher is the service he wants to use more,
because the admin MCP's `fetch_page` leans on it whenever a site blocks a direct lookup. Today the service
runs 3 browsers with 1 reserved for interactive callers, so several agents looking pages up at once queue
for that one slot. Once the fetcher has run cleanly on `ultra` for a day, the next change raises the browser
count and the number reserved for interactive callers, and the container's memory limit with them, sized
from what a browser measures on the new host (about 1.5 GB each on the Mini). Per-site spacing stays as it
is. That change gets its own short design; it is named here so the VM is sized for it now.

### Who runs what

Claude Code's auto mode refuses to run `provision` and Cloudflare applies; Shane runs them with `!`. Manual
steps for Shane, to be listed in the runbook:

- Reserve the new host's LAN address on the router.
- In the BIOS, power on after power loss.
- Create the healthchecks.io check for `ultra`'s NIC watchdog and add the new host's values to SOPS.
- Each `provision` run, each tunnel switch, stopping and later destroying the old VMs.

### Documentation and tests

- `docs/features/home-server.md` describes both hosts, the split, the quirks, `--host`, per-role tunnels and
  the move procedure. No per-class docs. No house addresses, tokens or ping URLs in any committed file.
- The shell tests under `deployment/home-server/test/` cover host selection, the per-host role lists and
  everything that now follows them, the quirks, per-role tunnels and the one-host-per-role rule. The CI
  home-server job has a 5-minute limit; new tests keep within it.

## Left to the builder

- The file format and key naming for per-host settings and secrets.
- How per-role tunnel state is stored.
- Whether the converge steps for quirks live in `lib/host.sh` or a new file.
- The exact `--verify` wording and check order.
