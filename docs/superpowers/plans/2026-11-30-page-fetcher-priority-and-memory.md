# Page Fetcher Admin Priority and Memory Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stop the page fetcher's OOM kills and give admin `fetch_page` calls a reserved browser, a place at the front of the queue, and immunity from the bulk jobs' circuit breaker.

**Architecture:** The Python service gains a priority (from an `X-Fetch-Priority` header) that its `Limiter` honours with a reserved slot and queue-jumping; Rails' `PageFetcher::Client` gains `priority: :interactive`, which sends the header and skips the breaker, and the admin endpoint uses it. The container, VM 120 and the host ZFS ARC cap are resized to fit three browsers.

**Tech Stack:** Python 3.12 / asyncio / FastAPI (`data-sources/`, `uv`, pytest, ruff); Rails 8 / Faraday / Minitest + WebMock + Mocha (`web-app/`); Docker Compose and bash provisioning (`deployment/home-server/`).

**Spec:** `docs/superpowers/specs/2026-11-30-page-fetcher-priority-and-memory-design.md`

## Global Constraints

- Header name `X-Fetch-Priority`; value `interactive` (case-insensitive, surrounding whitespace ignored) means interactive; absent or any other value means bulk. Never a body field (request models are `extra="forbid"`).
- `FETCHER_MAX_CONCURRENCY` default 2 → **3**; new `FETCHER_INTERACTIVE_RESERVED` default **1**, minimum 0, must be `< FETCHER_MAX_CONCURRENCY` (boot failure otherwise). `0` turns the reservation off.
- Bulk never holds more than `max_concurrency - interactive_reserved` slots; an interactive fetch never waits for a slot while one is free, and never queues behind a bulk fetch that is waiting for a slot.
- Per-host spacing (`FETCHER_HOST_INTERVAL_MS`, 2000) applies to every start, interactive included, measured between actual starts. Bulk-to-bulk behaviour (host lock, spacing before the slot wait, "a fetch waiting on its host holds no global slot") is unchanged.
- Fetcher container `mem_limit` 2g → **4608m** (4.5 GB) unless Task 1's measurement says otherwise; `shm_size` stays `1g`. VM 120 `MEM` 4096 → **6144**. Default `ARC_MAX_BYTES` 8589934592 → **6442450944** (6 GiB).
- **Stop rule (spec §2):** if Task 1 shows three browsers need more than a 4.5 GB container / 6 GB VM, stop and report the numbers to Shane. Do not raise the VM further, lower the ARC further, or cut bulk below two browsers.
- Rails: `PageFetcher::Client.new(priority: :bulk)` default; `:interactive` sends the header and never touches the breaker (no check, no recorded failure, no reset). Error classes and mapping otherwise unchanged.
- Never run `provision`, never touch VM 120 or the host: rollout is Shane's (end of plan). Never commit to `main`. Repo is public: no house IPs or tokens in anything committed.
- Python from `data-sources/`: `uv run pytest`, `uv run ruff check .`, `uv run ruff format --check .`. Rails from `web-app/`: `bin/rails test`, `bundle exec standardrb`. Home server: `deployment/home-server/test/run.sh`.

## Review Focus

1. **A slot wait cancelled by the budget** (interactive or bulk) must leak no slot and leave no phantom "interactive waiter" that blocks bulk forever. → Task 2, `test_a_timed_out_interactive_waiter_stops_blocking_bulk`.
2. **Two interactive calls to the same host at once** must still start ≥ one interval apart (the spacing claim must be atomic, not "both read the same last start"). → Task 2, `test_interactive_starts_to_one_host_are_spaced`.
3. **An interactive start between a bulk fetch's spacing check and its slot** must push that bulk start back by the interval, not let them start together. → Task 2, `test_a_bulk_start_after_an_interactive_one_is_spaced`.
4. **A header value with odd casing/whitespace or a garbage value** behaves predictably (`" Interactive "` → interactive, `"urgent"` → bulk, never a 422). → Task 3, `test_priority_header_parsing`.
5. **The admin endpoint while the bulk breaker is open** still reaches the service (the whole point). → Task 4, `"an interactive client fetches even when the shared breaker is open"`.

---

### Task 1: Measure per-browser memory locally (gate)

No code. Decides the numbers Task 5 writes. Run in the worktree; Docker on this machine.

**Files:**
- Create (scratchpad, not committed): `$SCRATCH/fetcher-measure.override.yml`

- [ ] **Step 1: Write the override** — `services.fetcher`: `mem_limit: 8g`, `environment: {FETCHER_MAX_CONCURRENCY: "3"}`. (Only raises the cap so the measurement isn't cut short.)

- [ ] **Step 2: Start the service**

Run (from `data-sources/`): `docker compose -f docker-compose.yml -f $SCRATCH/fetcher-measure.override.yml up -d --build --wait fetcher`
Expected: `fetcher` healthy; `curl -s localhost:8081/health` returns JSON.

- [ ] **Step 3: One browser** — reset nothing; read `docker exec <fetcher container> cat /sys/fs/cgroup/memory.peak` before, then POST one fetch each to a bookshop.org book URL (`https://bookshop.org/a/<any>/9780743273565`, `wait_until: "load"`) and a penguinrandomhouse.com book page, then read `memory.peak` again. Restart the container between the two so each peak is one browser's. Record both peaks.

- [ ] **Step 4: Three browsers** — restart the container, fire three fetches concurrently (two bookshop.org ISBNs + one penguinrandomhouse.com page; the 2 s host spacing still lets them overlap), read `memory.peak`. Repeat 3 times; record the max.

- [ ] **Step 5: Decide** — container limit = max three-browser peak + 25% headroom, rounded up to 256 MB. If ≤ 4608m: Task 5 uses 4608m and VM 6144. If above: **stop** (Global Constraints stop rule) and report all peaks to Shane. Tear down: `docker compose ... down`. Record the numbers in the Task 5 commit message and the doc.

### Task 2: Limiter priority lane

**Files:**
- Modify: `data-sources/src/fetcher/limiter.py`
- Test: `data-sources/tests/fetcher/test_limiter.py`

**Interfaces:**
- Produces: `Priority = Literal["interactive", "bulk"]` in `fetcher/limiter.py`; `Limiter(max_concurrency: int, host_interval_s: float, clock=time.monotonic, interactive_reserved: int = 0)`; `Limiter.slot(host: str, budget: Budget, priority: Priority = "bulk") -> AsyncContextManager[bool]` (yields `waited` as today). Existing call sites and tests keep working unchanged (defaults reproduce today's behaviour).

- [ ] **Step 1: Write the failing tests** (alongside the existing eight, which must still pass unchanged)

```python
async def test_bulk_never_holds_the_reserved_slot():
    limiter = Limiter(max_concurrency=3, host_interval_s=0, interactive_reserved=1)
    # peak concurrent bulk holders across 6 bulk fetches to distinct hosts == 2

async def test_an_interactive_fetch_takes_the_reserved_slot_at_once_while_bulk_is_full():
    # hold 2 bulk slots open (events); interactive slot("x.example", Budget(5), "interactive")
    # enters in < 0.05 s and yields waited is False

async def test_interactive_may_use_any_free_slot():
    # reserved=1, max=3, no bulk running: 3 interactive fetches hold slots at once (peak == 3)

async def test_a_freed_slot_goes_to_a_waiting_interactive_before_a_waiting_bulk():
    # max=3, reserved=1: bulk A and bulk C hold both bulk slots, interactive I1 holds the third;
    # bulk B and interactive I2 wait; release A -> I2 enters and B is still waiting (B is under the
    # bulk cap here, so only the interactive-first rule holds it back); release C -> B enters

async def test_an_interactive_fetch_does_not_queue_behind_bulk_waiting_on_its_host():
    # max=3, reserved=1, interval 0.2: two bulk fetches to b.example and c.example hold both bulk slots;
    # bulk fetch to a.example is waiting for a slot (holding a.example's host lock);
    # an interactive fetch to a.example enters within interval + 0.05 s of a.example's last start

async def test_interactive_starts_to_one_host_are_spaced():
    # interval 0.2, reserved=1, max=3: three concurrent interactive fetches to a.example;
    # gaps between recorded starts all >= 0.19

async def test_a_bulk_start_after_an_interactive_one_is_spaced():
    # interval 0.2: interactive to a.example starts; a bulk to a.example started right after
    # records its start >= 0.19 s later

async def test_a_timed_out_interactive_waiter_stops_blocking_bulk():
    # max=2, reserved=1: bulk A + interactive I1 hold both; interactive I2 waits with Budget(0.1) -> StageTimeout
    # "waiting for a slot"; then release A: a waiting bulk B enters (no phantom interactive waiter)

async def test_an_interactive_spacing_wait_longer_than_the_budget_times_out_and_frees_its_slot():
    # interval 10: start a.example; interactive to a.example with Budget(0.5) raises StageTimeout
    # "waiting for host spacing" at once; afterwards all slots are free (max concurrent acquire succeeds)
```

Each test names its exact assertions as in the comments; use `asyncio.Event` to hold slots and `time.monotonic()` for starts, as the existing tests do.

- [ ] **Step 2: Run to verify they fail**

Run (from `data-sources/`): `uv run pytest tests/fetcher/test_limiter.py -v`
Expected: the new tests FAIL (unexpected keyword `interactive_reserved` / `priority`); the old eight PASS.

- [ ] **Step 3: Implement in `fetcher/limiter.py`**

Replace the `asyncio.Semaphore` with counters under an `asyncio.Condition`: `_held`, `_held_bulk`, `_interactive_waiting`. Acquire rules — interactive: `_held < max`; bulk: `_held < max and _held_bulk < max - reserved and _interactive_waiting == 0`. Release does `notify_all()`. The interactive waiter count is incremented before waiting and decremented in a `finally`, so a budget cancellation leaves nothing behind.

Spacing becomes a per-host *claim* made after the slot is held, atomically (no `await` between read and write):

```
start_at = max(now, last_start[host] + interval)
if start_at - now >= budget.remaining(): raise StageTimeout("waiting for host spacing")   # slot released by the finally
last_start[host] = start_at
if start_at > now: waited = True; await asyncio.sleep(start_at - now)
```

Bulk keeps its current pre-slot path (host lock → spacing wait → slot wait, lock released after) and then makes the same claim (normally a no-op; non-zero only when an interactive start slipped in). Interactive skips the host lock and the pre-slot spacing wait: slot first, then the claim. `waited` is True if any lock, spacing or slot wait happened. Update the module docstring: the reserved slot, interactive ordering, and that interactive spacing is waited while holding a slot.

- [ ] **Step 4: Run to verify they pass**

Run: `uv run pytest tests/fetcher/test_limiter.py -v && uv run ruff check . && uv run ruff format --check .`
Expected: all PASS, ruff clean.

- [ ] **Step 5: Commit**

```bash
git add data-sources/src/fetcher/limiter.py data-sources/tests/fetcher/test_limiter.py
git commit -m "Fetcher limiter: reserved interactive slot; interactive fetches go ahead of queued bulk"
```

### Task 3: Settings, request priority, header and log line

**Files:**
- Modify: `data-sources/src/fetcher/settings.py`, `data-sources/src/fetcher/fetcher.py` (`FetchRequest`, `FileFetchRequest`, `_LogLine`, `Fetcher.__init__`, `_run`, `fetch`, `fetch_file`), `data-sources/src/fetcher/api/routes.py`
- Test: `data-sources/tests/fetcher/test_settings.py`, `data-sources/tests/fetcher/test_fetcher.py`, `data-sources/tests/fetcher/test_api.py`

**Interfaces:**
- Consumes: `Priority`, `Limiter(..., interactive_reserved=)`, `Limiter.slot(host, budget, priority)` from Task 2.
- Produces: `Settings.interactive_reserved: int = 1`, `Settings.max_concurrency: int = 3`; `FetchRequest.priority: Priority = "bulk"`, `FileFetchRequest.priority: Priority = "bulk"`; log line key `"priority"`; header `X-Fetch-Priority` on `/fetch` and `/fetch_file`.

- [ ] **Step 1: Write the failing tests**

`test_settings.py`:
- update `test_defaults_match_the_spec_when_nothing_is_set`: `max_concurrency == 3`, `interactive_reserved == 1`.
- add `FETCHER_INTERACTIVE_RESERVED` to the module's variable list and to `test_every_variable_is_read` (e.g. `"FETCHER_INTERACTIVE_RESERVED": "2"` with `FETCHER_MAX_CONCURRENCY: "4"` → `interactive_reserved == 2`).
- `test_interactive_reserved_may_be_zero`: `{"FETCHER_INTERACTIVE_RESERVED": "0"}` → `0`.
- `test_a_negative_reservation_fails_startup`: `"-1"` → `ConfigurationError` naming `FETCHER_INTERACTIVE_RESERVED`.
- `test_a_reservation_of_every_slot_fails_startup`: `{"FETCHER_MAX_CONCURRENCY": "2", "FETCHER_INTERACTIVE_RESERVED": "2"}` → `ConfigurationError` whose message names both variables.

`test_api.py`:
- `test_priority_header_parsing` (parametrized): `("interactive", "interactive")`, `(" Interactive ", "interactive")`, `("bulk", "bulk")`, `("urgent", "bulk")`, `(None, "bulk")` — POST `/fetch` with/without the header returns 200 and the fake fetcher/limiter saw that priority (assert via the fetch log line's `"priority"` or the `FetchRequest` the route built — use the existing test fakes' recording, whichever `tests/fetcher/fakes.py` already exposes).
- `test_fetch_file_takes_the_priority_header`: `/fetch_file` with `X-Fetch-Priority: interactive` → priority `"interactive"`.
- `test_the_priority_is_never_a_body_field`: `{"url": PAGE_URL, "priority": "interactive"}` → 422 naming `priority`.

`test_fetcher.py`:
- `test_the_log_line_names_the_priority`: an interactive `FetchRequest` logs `"priority": "interactive"`; a default one logs `"bulk"`.
- `test_the_fetcher_builds_its_limiter_with_the_reservation`: `Settings(max_concurrency=3, interactive_reserved=1)` → with two bulk fetches held open, an interactive fetch completes (fake browser) without waiting.

- [ ] **Step 2: Run to verify they fail**

Run: `uv run pytest tests/fetcher/test_settings.py tests/fetcher/test_api.py tests/fetcher/test_fetcher.py -v`
Expected: new/updated tests FAIL; others PASS.

- [ ] **Step 3: Implement**

- `settings.py`: `interactive_reserved` read with `_int(env, "FETCHER_INTERACTIVE_RESERVED", cls.interactive_reserved, 0)`; after building, `if settings.interactive_reserved >= settings.max_concurrency: raise ConfigurationError(f"FETCHER_INTERACTIVE_RESERVED={...} must be below FETCHER_MAX_CONCURRENCY={...}")`.
- `fetcher.py`: `priority` fields on both request dataclasses and `_LogLine` (`priority: str = "bulk"`, so `_FileLogLine` inherits it); `Limiter(settings.max_concurrency, settings.host_interval_ms / 1000, interactive_reserved=settings.interactive_reserved)`; `_run(..., priority)` sets `line.priority` and passes it to `slot`.
- `routes.py`: `x_fetch_priority: str | None = Header(default=None)` on both routes; a module function `priority_from_header(value: str | None) -> Priority` (`"interactive"` iff `value.strip().lower() == "interactive"`); build `FetchRequest(**body.model_dump(), priority=...)`.

- [ ] **Step 4: Run the whole fetcher suite and lint**

Run: `uv run pytest tests/fetcher -v && uv run ruff check . && uv run ruff format --check .`
Expected: all PASS, ruff clean.

- [ ] **Step 5: Commit**

```bash
git add data-sources/src/fetcher data-sources/tests/fetcher
git commit -m "Fetcher: X-Fetch-Priority header, FETCHER_INTERACTIVE_RESERVED, three browsers by default"
```

### Task 4: Rails interactive client and the admin endpoint

**Files:**
- Modify: `web-app/app/lib/page_fetcher/client.rb`, `web-app/app/controllers/api/v1/admin/books/fetch_pages_controller.rb`
- Test: `web-app/test/lib/page_fetcher/client_test.rb`, `web-app/test/controllers/api/v1/admin/books/fetch_pages_controller_test.rb`

**Interfaces:**
- Produces: `PageFetcher::Client.new(config: nil, breaker: nil, priority: :bulk)`; `PRIORITIES = %i[bulk interactive].freeze`; `#priority` reader. Unknown priority → `ArgumentError`.

- [ ] **Step 1: Write the failing tests**

`client_test.rb` (reuse `setup`'s `@config`/`@breaker`; build `interactive = PageFetcher::Client.new(config: @config, breaker: @breaker, priority: :interactive)`):
- `"an interactive client sends X-Fetch-Priority: interactive"` — `assert_requested :post, FETCH_URL, headers: {"X-Fetch-Priority" => "interactive"}`; same for `fetch_file` to `FILE_FETCH_URL`.
- `"a bulk client sends no priority header"` — `assert_requested(:post, FETCH_URL) { |req| !req.headers.key?("X-Fetch-Priority") }`.
- `"an interactive client fetches even when the shared breaker is open"` — open `@breaker` with five bulk `browser_error`s via `@client`; `interactive.fetch(PAGE_URL)` against a 200 stub returns the page; `assert @breaker.open?` still (an interactive success does not reset it).
- `"interactive failures never count against the breaker"` — five 502 `browser_error`s through `interactive` each raise `ServerError`; `refute @breaker.open?`; a sixth raises `ServerError`, never `CircuitOpenError`.
- `"interactive calls keep the error mapping"` — 422 → `ClientError`, 502 `upstream_unreachable` → `UpstreamError`, timeout → `TimeoutError`, connection failure → `NetworkError`.
- `"an unknown priority is an ArgumentError"` — `PageFetcher::Client.new(config: @config, priority: :urgent)`.

`fetch_pages_controller_test.rb`:
- `"the admin endpoint uses an interactive client"` — `PageFetcher::Client.expects(:new).with(priority: :interactive).returns(client)` where `client` is a stub returning the existing test's page; request succeeds with 200.

- [ ] **Step 2: Run to verify they fail**

Run (from `web-app/`): `bin/rails test test/lib/page_fetcher/client_test.rb test/controllers/api/v1/admin/books/fetch_pages_controller_test.rb`
Expected: new tests FAIL (`unknown keyword: :priority`).

- [ ] **Step 3: Implement**

- `client.rb`: validate and store `priority`; `build_connection` adds `conn.headers["X-Fetch-Priority"] = "interactive"` only for `:interactive`; in `perform`, run the post-and-classify block through `breaker.call { ... }` for `:bulk` and call it directly for `:interactive` (one private method `guarded { ... }` choosing between the two). The existing `rescue` mapping stays around both. Update the class comment: interactive calls bypass the breaker and why (spec §3).
- `fetch_pages_controller.rb`: `PageFetcher::Client.new(priority: :interactive).fetch(...)`. Update its header comment (no open-breaker 503 from the shared breaker any more).

- [ ] **Step 4: Run tests and lint**

Run: `bin/rails test test/lib/page_fetcher test/controllers/api/v1/admin/books/fetch_pages_controller_test.rb && bundle exec standardrb app/lib/page_fetcher app/controllers/api/v1/admin/books/fetch_pages_controller.rb test/lib/page_fetcher test/controllers/api/v1/admin/books/fetch_pages_controller_test.rb`
Expected: all PASS, no offenses.

- [ ] **Step 5: Commit**

```bash
git add web-app/app/lib/page_fetcher/client.rb web-app/app/controllers/api/v1/admin/books/fetch_pages_controller.rb web-app/test/lib/page_fetcher/client_test.rb web-app/test/controllers/api/v1/admin/books/fetch_pages_controller_test.rb
git commit -m "PageFetcher::Client priority: admin fetch_page is interactive and bypasses the shared breaker"
```

### Task 5: Sizing (compose, VM, ARC) and docs

**Files:**
- Modify: `data-sources/docker-compose.yml` (`fetcher`), `deployment/home-server/lib/vm.sh:23`, `deployment/home-server/lib/host.sh:13`, `docs/features/home-server.md`, `docs/features/page-fetcher-service.md`
- Test: `deployment/home-server/test/compose_config_test.sh`, `deployment/home-server/test/provision_test.sh:168`

**Interfaces:**
- Consumes: Task 1's numbers; Task 3's `FETCHER_INTERACTIVE_RESERVED`.

- [ ] **Step 1: Write the failing tests**

- `compose_config_test.sh`: replace `t_fetcher_untouched`'s `mem_limit != null` with an exact check `($f.mem_limit == 4831838208 or $f.mem_limit == "4831838208" or $f.mem_limit == "4608m")` (or Task 1's value), plus `$f.environment.FETCHER_MAX_CONCURRENCY == "3" and $f.environment.FETCHER_INTERACTIVE_RESERVED == "1"`; keep the no-cloudflared check. Register it the way the file registers its other tests.
- `provision_test.sh:168`: the fixture `qm list` row for 120 becomes `6144` (and any assertion that reads it).
- If `provision_test.sh` (or another file under `test/`) asserts the ARC default, change it to `6442450944`; if none does, add one beside the existing host-setup tests: provisioning with no `ARC_MAX_BYTES` writes `options zfs zfs_arc_max=6442450944`.

- [ ] **Step 2: Run to verify they fail**

Run: `deployment/home-server/test/run.sh`
Expected: the changed tests FAIL; the rest PASS (note `nic_watchdog_test.sh` takes several minutes).

- [ ] **Step 3: Implement**

- `docker-compose.yml` `fetcher`: `mem_limit: 4608m` (comment: three browsers, measured peak from Task 1, date); `FETCHER_MAX_CONCURRENCY: "${FETCHER_MAX_CONCURRENCY:-3}"`; add `FETCHER_INTERACTIVE_RESERVED: "${FETCHER_INTERACTIVE_RESERVED:-1}"`.
- `vm.sh:23`: `MEM=6144`.
- `host.sh:13`: default `6442450944`; comment: lowered from 8 GiB 2026-11-30 to make room for VM 120 (VMs 54 GB + ARC 6 GiB ≤ 62 GB).
- `docs/features/home-server.md`: VM table row 120 → 6 GB; `ARC_MAX_BYTES` row → default 6 GiB and why; a short note under the fetcher section on the 2026-11-30 OOM finding and sizing (measured numbers).
- `docs/features/page-fetcher-service.md`: "Two at once" bullet → three browsers, one reserved for interactive; the settings list gains `FETCHER_INTERACTIVE_RESERVED (1)` and `FETCHER_MAX_CONCURRENCY (3)`; the request section documents `X-Fetch-Priority`; the client section documents `priority:` and the breaker bypass; the `fetch_page` paragraph (line ~311) drops "shares … circuit breaker with the Goodreads enrichment" and says it is interactive: reserved slot, ahead of queued bulk fetches, never refused by the breaker.

- [ ] **Step 4: Run all suites**

Run: `deployment/home-server/test/run.sh` ; (from `data-sources/`) `uv run pytest && uv run ruff check . && uv run ruff format --check .` ; (from `web-app/`) `bin/rails test && bundle exec standardrb`
Expected: all PASS, no new warnings in the Rails run.

- [ ] **Step 5: Commit**

```bash
git add data-sources/docker-compose.yml deployment/home-server docs/features/home-server.md docs/features/page-fetcher-service.md
git commit -m "Fetcher sizing: 4.5 GB container, three browsers, VM 120 6 GB, ARC cap 6 GiB"
```

## Rollout (Shane; not an implementer task)

1. **Before merging**, from this branch's checkout: `provision --ref main` (ARC cap applied first, then VM 120 memory; VMs keep tracking `main`). Restart VM 120 so the 6 GB takes effect. Confirm with `ssh pve-mini qm config 120 | grep memory` and `cat /sys/module/zfs/parameters/zfs_arc_max`.
2. Merge. Rails deploys at once (admin calls stop using the breaker); VM 120 picks up `main` within 15 minutes.
3. Next overnight window (00:00–06:00 UTC): VM 120 `journalctl -k | grep -c 'Killed process'` is 0; `docker inspect` shows no new restarts; an admin `fetch_page` during the window answers promptly and the service log line shows `"priority": "interactive"`.
