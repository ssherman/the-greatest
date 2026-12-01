# Page fetcher: admin priority and enough memory

Date: 2026-11-30. Status: design, awaiting approval.

## Why

The admin MCP `fetch_page` tool returns `503 service_unavailable (CircuitOpenError)` during the overnight
bulk window. Investigated 2026-11-30/12-01 (UTC):

- **The home server is healthy.** Host up 19 days, no NIC hang, fetcher VM 120 and its tunnel up.
- **The fetcher container is OOM-killed under two concurrent browsers.** It is capped at 2 GB
  (`data-sources/docker-compose.yml`: `mem_limit: 2g`, `shm_size: 1g`) and runs
  `FETCHER_MAX_CONCURRENCY=2` browsers. Firefox's `WebExtensions` process (uBlock Origin) was at
  ~800–980 MB anon RSS each time the memcg killed it. 20 container restarts, `OOMKilled=true`, 8
  `"a browser did not close within 5s"` exits in 24 h.
- **The kills track the two bulk callers overlapping.** Bookshop.org stock checks
  (`Books::BookshopCheckJob`, ~400 fetches/h all day) alone: almost no kills. With the Penguin Random House
  publisher intake running beside them (~00:00–06:00 UTC, ~230 fetches/h): 700–1,066 kills/h. The admin
  calls that failed landed at ~03:00 UTC, inside that window.
- **One breaker for every caller.** `PageFetcher::Client` uses one Redis-backed breaker
  (`key: "page_fetcher"`, 5 consecutive failures, 60 s cooldown) shared by all Sidekiq workers and the
  admin endpoint. Bulk jobs' `browser_error` (502) and `navigation_timeout` (504) trip it; the admin call is
  refused before it reaches the service.
- **Admin calls also queue behind bulk work.** The service has one pool of slots; when the two bulk
  callers hold both, an admin call waits for a slot inside its 45 s budget.

Shane's direction: fix the memory, keep admin calls out of the bulk jobs' failures, and **admin calls take
priority over slow scheduled jobs**.

## Goals

1. The fetcher container stops being OOM-killed under its normal load (bulk callers + an admin call).
2. An admin `fetch_page` call never waits behind bulk jobs for a browser slot.
3. Bulk callers' failures never refuse an admin call.

## Non-goals

- Making one browser use less memory (why uBO's process reaches ~1 GB). Worth a look later; not needed once
  the container is sized for what it actually uses.
- Changing what the breaker counts for bulk callers. With the OOMs gone it should trip only when the
  service is really unhealthy, which is what it is for.
- More bulk throughput. Bulk callers keep the two browsers they have today.

## Anti-goals

- Host memory overcommitted so that the host OOM-kills a VM (OL, Wikidata or pgverify). Taking memory for
  the fetcher must not create a worse outage elsewhere.
- A deploy window where every fetch fails because Rails and the service disagree about the request shape.

## Approaches considered

1. **More memory only.** Fixes the crashes, so the breaker stops tripping; admin calls still queue behind
   bulk work and still share the breaker. Doesn't meet goal 2.
2. **Shrink per-browser memory.** Possibly the root cause, open-ended investigation, no priority. Deferred
   (non-goal).
3. **Separate admin from bulk only (no memory).** Admin calls stop being refused by the breaker, but the
   container still crashes, killing admin fetches mid-flight too.

**Chosen: 1 + 3, plus a reserved slot** (Shane, 2026-11-30): size the container for three browsers, reserve
one of the three for interactive calls, and keep interactive calls off the bulk breaker.

## Design

### 1. Fetcher service (`data-sources/src/fetcher/`): an interactive lane

- Requests carry a priority: **interactive** or **bulk**. Rails sends it in a request header,
  `X-Fetch-Priority: interactive`; no header (or any other value) means bulk. A header rather than a body
  field because the request models are `extra="forbid"`: a body field sent by new Rails to the old service
  would 422 every fetch for up to 15 minutes, since Rails deploys on merge and the VM picks up `main` on its
  15-minute timer. An unknown header is ignored by the old service, so either side can deploy first.
- `Limiter` gets a reserved-slot rule: total browsers = `FETCHER_MAX_CONCURRENCY` (new default **3**);
  bulk fetches may hold at most `FETCHER_MAX_CONCURRENCY - FETCHER_INTERACTIVE_RESERVED` (new setting,
  default **1**) of them; interactive fetches may take any free slot. So bulk keeps its 2 browsers and an
  interactive call always finds a slot free unless another interactive call holds it.
- **Interactive goes ahead of queued bulk fetches for the same host** (Shane: "admin calls should be a
  priority over slow scheduled jobs"). Today a fetch holds its host's lock while it waits for a slot, so an
  admin call to bookshop.org would queue behind a bookshop check that is itself waiting for a bulk slot, for
  up to ~30 s of its 45 s budget. That must not happen: an interactive call never waits behind a bulk fetch
  that is waiting for a slot. It still honours the host interval measured from the last fetch that actually
  *started* on that host (at most `FETCHER_HOST_INTERVAL_MS`, 2 s), so politeness to the site is unchanged.
  Bulk-to-bulk ordering and spacing stay exactly as today.
- The log line gains `"priority"`.
- Settings validation: `FETCHER_INTERACTIVE_RESERVED` must be `>= 0` and `< FETCHER_MAX_CONCURRENCY`
  (startup error otherwise, the same way `default_timeout_ms > max_timeout_ms` is today). `0` turns the
  reservation off.

### 2. Memory sizing

- **Measure first, locally.** Before choosing the numbers, run the fetcher image locally
  (`docker compose up fetcher` from `data-sources/`) and measure the container's peak memory with one fetch
  at a time and then three at once, on bookshop.org and penguinrandomhouse.com pages (the two bulk
  workloads). *My call*: local, not on VM 120, so no bulk pause and no production step; the per-browser
  figure is Firefox's, not the kernel's, so it carries over. The numbers below assume ~1.2 GB per browser,
  from the OOM records; replace them with the measurement.
- **Stop rule.** If three browsers need more than the 4.5 GB container / 6 GB VM below, stop and bring the
  numbers back to Shane rather than taking more host memory or cutting bulk below two browsers. (A second
  home server is on order, 2026-11-30; moving the fetcher there is a separate decision.)
- Container (`data-sources/docker-compose.yml`, `fetcher`): `mem_limit` 2g → **4.5g** (3 browsers × ~1.2
  GB + `/dev/shm` use + the API process). Keep `memswap_limit` unset/equal as today. `shm_size` stays 1g.
- VM 120 (`deployment/home-server/lib/vm.sh`): `MEM` 4096 → **6144**. Provision already detects memory
  drift and applies it with `qm set` (a VM restart is needed for it to take effect).
- **Host headroom** (anti-goal 1): the host has 62 GB; running VMs total 52 GB (balloon off, so they can
  each use all of it) plus a ZFS ARC capped at 8 GiB. Adding 2 GB to VM 120 would leave ~0 GB worst case.
  So lower the ARC cap 8 → **6 GiB** (`ARC_MAX_BYTES` in provision, `lib/host.sh`). *My call*: the VMs keep
  their own page caches, so the host ARC double-caches their disks and gives the least back per GB; OL's
  service was measured CPU-bound on parquet, not disk-bound. Worst case after: 54 GB VMs + 6 GB ARC = 60 of
  62 GB.

### 3. Rails (`web-app/app/lib/page_fetcher/client.rb` and the admin endpoint)

- `PageFetcher::Client.new(priority: :bulk)` (default `:bulk`, so the three bulk callers don't change).
  `priority: :interactive` sends `X-Fetch-Priority: interactive`.
- **Interactive calls bypass the breaker entirely.** The breaker exists so a fleet of Sidekiq jobs stops
  hammering a dead service; one admin call at a time doesn't need it, and a dead service answers an admin
  call quickly anyway (connection refused / tunnel 502 / Access 403 are fast). Interactive calls also never
  record failures, so they can't trip the bulk breaker either. Error mapping (`ClientError`, `UpstreamError`,
  `ServerError`, `TimeoutError`, `NetworkError`) is unchanged, so the admin endpoint's 422/502/503 mapping
  still works; it just never sees `CircuitOpenError` again.
- `Api::V1::Admin::Books::FetchPagesController#fetch` builds the client with `priority: :interactive`.
- Faraday's logger: the new header isn't sensitive; nothing to filter.

### 4. Docs

- `docs/features/page-fetcher-service.md`: the priority header, the reserved slot, the new defaults and
  setting, and that interactive calls bypass the breaker.
- `docs/features/home-server.md`: VM 120 memory and the ARC cap.

## Rollout

The VM reads `data-sources/docker-compose.yml` from `main` on its 15-minute timer, so merging first would
give a 4.5 GB, three-browser container to a 4 GB VM; the guest kernel's OOM killer could then take out
`cloudflared` and the whole fetcher. So the VM grows **before** the merge (*my call*, one PR):

1. Before merging, Shane runs `provision --ref main` from the branch checkout (auto mode can't run it). It
   reads `MEM` and `ARC_MAX_BYTES` from the local checkout while the VMs keep tracking `main`, so nothing
   follows the branch (GitHub deletes it at merge). Order: ARC cap first, then VM 120 memory, then restart
   VM 120. The old 2 GB / two-browser container is harmless on a 6 GB VM.
2. Merge. Rails deploys on merge; the fetcher VM picks up `main` within 15 minutes. The header is ignored
   until then; admin calls bypass the breaker as soon as Rails deploys.
3. Verify the next overnight window: zero `oom-kill` lines in VM 120's kernel log, and an admin
   `fetch_page` during the bulk window returns promptly with `"priority": "interactive"` in the service log.

## Left to the builder

- Exact `Limiter` mechanics (two semaphores vs a counted condition), as long as: interactive never waits for
  a slot while one is free, never queues behind a bulk fetch waiting for a slot, bulk never holds more than
  its share, bulk-to-bulk host spacing is unchanged, and the `waited` flag keeps its meaning.
- Whether `fetch_file` also takes the header (it should, same route through `_run`; no current interactive
  caller uses it).
- Tests: Python limiter/settings/header tests; Rails client tests for the header and the breaker bypass;
  controller test that the admin endpoint uses the interactive client. The home-server shell tests that
  check vm.sh values, if any, updated to match.
