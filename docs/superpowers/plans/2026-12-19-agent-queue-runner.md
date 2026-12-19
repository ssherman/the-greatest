# Agent Queue Runner Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One command that asks the books site which agent queues have work and drains them with short Codex sessions, each in its own secret-free container, in dependency order, stopping at a Codex usage threshold.

**Architecture:** The site gains one read-only admin endpoint that lists the queues in work order with their waiting counts, token scope, lease, batch size and a single-batch prompt rendered from the existing Copy prompt templates. A new Python tool in `queue-runner/` polls it, reads Codex plan usage through `codex app-server`, and starts each session as a `docker run` of `codex exec` with that queue's prompt and token, then reads the session's JSON events and structured final report.

**Tech Stack:** Rails 8 (existing admin API, OpenAPI document, Minitest); Python 3.12 with uv, typer, httpx, rich, pytest, ruff; Docker; Codex CLI (version pinned in Task 0).

**Spec:** `docs/superpowers/specs/2026-12-19-agent-queue-runner-design.md`

## Global Constraints

- Public repository: code, commits, docs and PR text describe what the runner does, never a way to attack the site.
- Codex only, model `gpt-6.3-astra`, reasoning effort `high` (config defaults; overridable).
- Default concurrency 4; default usage threshold 80% of the weekly window; never launch at 100%.
- Default claims per session 1, overridable per queue; allowed range 1 to 5.
- Queue order (server-side, one place): `book_submissions`, `corrections`, `unapproved_lists`, `match_decisions`, `duplicates`, `book_facts`, `fact_check`, `author_facts`, `origin`, `categories`, `cover`.
- Batch sizes: enrichment queues 5; `corrections`, `book_submissions`, `match_decisions` 10; `duplicates` 25; `unapproved_lists` 1.
- Copy prompts on the admin pages must render byte-identical to before.
- One container per session; no host mounts except the session's empty scratch folder and the shared Codex-home named volume; network open; per-container memory, CPU and pids caps.
- Site tokens live only in the runner's config file on the host (`~/.config/queue-runner/config.toml`), passed to a session as one environment variable; never in the image or the Codex-home volume.
- Run output lives outside the repository (`~/queue-runner/runs/`).
- Rails conventions from AGENTS.md: services under `app/lib/services/`, `bundle exec standardrb`, Minitest 6, `bin/rails test` green with no new warnings.
- Python conventions from `data-sources/`: Python `>=3.12,<3.13`, `uv sync --locked`, `ruff check` and `ruff format --check` clean, pytest.

## Review Focus

- The site answers 5xx or times out mid-run: the runner retries (30 s, 60 s, 120 s), then stops with a message; it never drops queues or crashes with a traceback. (Task 5 test `test_site_unavailable_retries_then_stops`.)
- A session ends with no parseable structured report (crash, time limit, invalid JSON): it counts as a failure and the run goes on. (Task 4 test `test_parse_session_without_report_is_failure`, Task 5 test `test_two_failures_drop_queue`.)
- Ctrl-C mid-run: no new launches, every running session container is stopped, the summary is printed. (Task 5 test `test_interrupt_stops_sessions_and_summarises`.)
- The usage read fails or returns no weekly window: the runner launches nothing, says why, retries after 60 s, and stops after three failed reads. (Task 5 test `test_usage_unreadable_blocks_launches`.)
- A queue keeps reporting waiting rows but sessions claim nothing (rows taken by a parallel session, an hourly fill): two zero-claim sessions in a row drop that queue for the pass instead of looping forever. (Task 5 test `test_zero_claims_twice_drops_queue`.)

---

### Task 0: Prove the foundations (throwaway)

No code is kept from this task; its output is a short findings section appended to the spec under "Prove first", committed. If check 1 or 2 fails, stop and report to the owner before Task 1.

**Owner actions (ask before starting):** mint two personal tokens at `/developers/tokens` on the books host, each with an expiry: one `books:admin:write`, one `books:admin:merge`; hand them to the session through a file outside the repo. Run the Codex device login when step 2 asks.

- [ ] **Step 1:** Build a scratch image (outside the repo, in the session scratchpad): Debian slim, Node LTS, `npm i -g @openai/codex@<latest>`, curl, python3, poppler-utils, libvips-tools; non-root user `agent`; `CODEX_HOME=/home/agent/.codex`. Record the Codex version: this is the pinned version for Task 4.
- [ ] **Step 2:** `docker volume create qr-spike-codex`; run the image interactively with the volume at `CODEX_HOME` and run `codex login --device-auth`. Expected: `codex login status` prints "Logged in using ChatGPT".
- [ ] **Step 3 (check 1, MCP without approval):** write `config.toml` into the volume with `[mcp_servers.admin] url = "https://new.thegreatestbooks.org/api/mcp/admin"`, `bearer_token_env_var = "QUEUE_RUNNER_SITE_TOKEN"`, and sub-agents disabled. Run `codex exec --json --skip-git-repo-check -m gpt-6.3-astra "Call list_enrichment_queues, then call claim_enrichment_items with type \"<a type whose pending and claimed are both 0>\" and limit 1, and report both results." < /dev/null` with the write token. Try first with `--dangerously-bypass-approvals-and-sandbox`. Expected: both tool calls complete (no "user cancelled MCP tool call"); the claim returns an empty `data`. Record the exact flags and config keys that worked.
- [ ] **Step 4 (check 2, shared login):** start four containers at once on the same volume, each running a short read-only exec (`list_enrichment_queues`), three rounds a few minutes apart. Expected: twelve successes. A token refresh cannot be forced on demand, so also record whether `auth.json` changed during the rounds (compare its mtime and hash) and any 401 or "logged out" text. If no refresh happened, say so in the findings: the first real runs are then the refresh test, and Task 5's usage-unreadable and failure rules are what catch a lost login.
- [ ] **Step 5 (check 3, usage):** in the container run `codex app-server` and send JSON-RPC `initialize` then `account/rateLimits/read` over stdin. Record the response shape verbatim (redact nothing secret is in it) as a fixture for Task 4: `queue-runner/tests/fixtures/rate_limits.json`.
- [ ] **Step 6 (check 4, sub-agents):** with sub-agents disabled, run an exec told "start two sub-agents that each call list_enrichment_queues". Expected: no `spawn_agent` call in the JSON events. Record the feature keys used.
- [ ] **Step 7 (check 5, memory cap):** run two containers with `--memory 512m`; in one, have the exec run `python3 -c "b=bytearray(2*1024**3)"`. Expected: that container exits 137; the other completes.
- [ ] **Step 8 (check 6, structured report):** run step 3's prompt with `--output-schema` pointing at the report schema from Task 4 (`queue`, `claimed`, `finished`, `skipped`, `unfinished`, `note`) and `-o report.json`. Expected: `report.json` validates. Save one complete `--json` event stream as `queue-runner/tests/fixtures/session_ok.jsonl` and craft `session_usage_limit.jsonl` from a `turn.failed`/`error` event carrying "You've hit your usage limit" for Task 4.
- [ ] **Step 9:** append the findings (pinned Codex version, working flags and config keys, outcomes of checks 1 to 6) to the spec's "Prove first" section; keep the three fixture files for Task 4; delete the scratch image and volume. Commit:

```bash
git add docs/superpowers/specs/2026-12-19-agent-queue-runner-design.md queue-runner/tests/fixtures/
git commit -m "Agent queue runner: record the foundation checks"
```

---

### Task 1: Single-batch prompts and the queue catalog (Rails)

**Files:**
- Create: `web-app/app/lib/services/agent_queues/catalog.rb`
- Create: `web-app/config/mcp/books/prompts/_single_batch_rule.md.erb`
- Modify: `web-app/app/lib/services/agent_prompts.rb` (`self.call`, `#call`, `self.for_enrichment`, `self.for_unapproved_lists`)
- Modify: `web-app/config/mcp/books/prompts/{book_submissions,corrections,match_decisions,duplicates,unapproved_lists}.md.erb`, `web-app/config/mcp/books/prompts/enrichment/*.md.erb`
- Test: `web-app/test/lib/services/agent_queues/catalog_test.rb`, `web-app/test/lib/services/agent_prompts_test.rb` (extend)

**Interfaces:**
- Produces: `Services::AgentPrompts.call(domain:, queue:, single_batch: nil)`, `.for_enrichment(type, single_batch: nil)`, `.for_unapproved_lists(list: nil, single_batch: nil)`. `single_batch` is `nil` (Copy prompt) or `{claims: Integer, batch_limit: Integer, key: String}`.
- Produces: `Services::AgentQueues::Catalog::KEYS` (the order in Global Constraints) and `Services::AgentQueues::Catalog.call(domain:, claims: {}, default_claims: 1) -> Array<Hash>`, each hash `{key:, label:, waiting:, scope:, lease_minutes:, batch_limit:, prompt:}` with string keys' values as in the spec. `scope` is `"books:admin:merge"` for `book_submissions`, `corrections`, `match_decisions`, `duplicates`; `"books:admin:write"` for the rest. `lease_minutes`: 30 (`book_submissions`, `corrections`, enrichment), 60 (`match_decisions`, `duplicates`), 180 (`unapproved_lists`).

- [ ] **Step 1: Characterise the Copy prompts before touching them.** In the session scratchpad (not committed), write a runner script that renders, with `RAILS_ENV=test` against the test fixtures, `AgentPrompts.call(domain: "books", queue:)` for `book_submissions corrections match_decisions duplicates`, `for_unapproved_lists`, and `for_enrichment(type)` for every type in `Registry.for_domain("books")`, writing each to `before/<name>.md`. Run it.
- [ ] **Step 2: Write the failing tests.**

```ruby
# agent_prompts_test.rb
test "single-batch prompt drops the loop, the keep-watching line and the sub-agent line" do
  type = ::Services::EnrichmentQueue::Registry.find(domain: "books", slug: "origin")
  copy = Services::AgentPrompts.for_enrichment(type)
  batch = Services::AgentPrompts.for_enrichment(type, single_batch: {claims: 1, batch_limit: 5, key: "origin"})
  assert_includes copy, "Claim again"
  assert_includes copy, "Use sub-agents if you have them"
  refute_includes batch, "Claim again"
  refute_includes batch, "sub-agents if you have them"
  assert_includes batch, "Do not start sub-agents"
  assert_includes batch, "a `limit` of 5"
  assert_includes batch, "\"origin\""
end

test "single-batch prompt with several claims allows claiming again up to the limit" do
  batch = Services::AgentPrompts.call(domain: "books", queue: :corrections, single_batch: {claims: 3, batch_limit: 10, key: "corrections"})
  assert_includes batch, "at most 3 claims in all"
  refute_includes batch, "keep watching"
end
```

```ruby
# catalog_test.rb
test "lists every queue in work order with scope, lease and batch size" do
  rows = Services::AgentQueues::Catalog.call(domain: "books")
  assert_equal %w[book_submissions corrections unapproved_lists match_decisions duplicates book_facts fact_check author_facts origin categories cover], rows.map { _1[:key] }
  assert_equal ["books:admin:merge", 30, 10], rows.first.values_at(:scope, :lease_minutes, :batch_limit)
  assert_equal ["books:admin:write", 180, 1], rows.find { _1[:key] == "unapproved_lists" }.values_at(:scope, :lease_minutes, :batch_limit)
  assert_equal ["books:admin:merge", 60, 25], rows.find { _1[:key] == "duplicates" }.values_at(:scope, :lease_minutes, :batch_limit)
  assert_equal ["books:admin:write", 30, 5], rows.find { _1[:key] == "origin" }.values_at(:scope, :lease_minutes, :batch_limit)
end

test "waiting counts what a claim would hand out" do
  # Arrange: one pending books.origin EnrichmentRequest, and one claimed with lease_expires_at 10 minutes ahead.
  rows = Services::AgentQueues::Catalog.call(domain: "books")
  assert_equal 1, rows.find { _1[:key] == "origin" }[:waiting]
end

test "claims override per queue" do
  rows = Services::AgentQueues::Catalog.call(domain: "books", claims: {"origin" => 3})
  assert_includes rows.find { _1[:key] == "origin" }[:prompt], "at most 3 claims in all"
  refute_includes rows.find { _1[:key] == "book_facts" }[:prompt], "claims in all"
end
```

Use real fixture names (check `test/fixtures/` before referencing any).

- [ ] **Step 3: Run them.** `cd web-app && bin/rails test test/lib/services/agent_queues/catalog_test.rb test/lib/services/agent_prompts_test.rb` — expected: FAIL (`uninitialized constant Services::AgentQueues`, unknown keyword `single_batch`).
- [ ] **Step 4: Implement.**
  - `_single_batch_rule.md.erb`, exact copy (locals `claims`, `batch_limit`, `key`):

```erb
This is one session of an automated run. Claim with a `limit` of <%= batch_limit %> and work every item of that claim. <% if claims > 1 %>Then claim again, at most <%= claims %> claims in all, and stop sooner when a claim returns nothing. <% end %>Do not start sub-agents, and do not wait to claim later: when you are done, stop. End with only the JSON report the run asks for: `queue` ("<%= key %>"), `claimed` (the rows your claims returned), `finished`, `skipped`, `unfinished` (claimed but neither finished nor skipped) and `note` (what you would otherwise have reported, in a few lines).
```

  - In each template, wrap the "Claim again" step, any "If you are asked to keep watching" sentence and the "Use sub-agents if you have them" paragraph so they render only when `single_batch` is nil, and render the partial in their place when it is set. Every template gets a `single_batch` local (nil by default). Whatever ERB mechanism you use, the Copy prompt output must stay byte-identical (Step 6 checks it).
  - `Catalog`: one `Entry = Struct.new(:key, :label, :scope, :lease_minutes, :batch_limit, :waiting, :prompt, keyword_init: true)` per key with `waiting` and `prompt` as lambdas of `(domain, single_batch)`. Waiting per queue: `WorkQueue::Lease.unleased(BookSubmissions::Claim.definition.claimable.call).count`; corrections the same over `Correction.pending.where(correctable_type: TypeRegistry.types_for_domain(domain))`; `Lists::Intake::Queue.waiting_count`; `MatchDecisions::Queue.waiting(domain).count`; `DuplicateCandidates::Queue.waiting(domain).count`; enrichment `WorkQueue::Lease.unleased(EnrichmentRequest.for_kind(type.kind).claimable).count`. Labels: the existing admin page names (for enrichment, `type.label`).
- [ ] **Step 5: Run the tests.** Expected: PASS.
- [ ] **Step 6: Prove the Copy prompts did not change.** Re-run the Step 1 script into `after/`; `diff -r before after` — expected: no output.
- [ ] **Step 7:** `bundle exec standardrb app/lib/services/agent_queues app/lib/services/agent_prompts.rb test/lib/services` clean. Commit:

```bash
git add web-app/app/lib/services/agent_queues web-app/app/lib/services/agent_prompts.rb web-app/config/mcp/books/prompts web-app/test/lib/services
git commit -m "Agent queues: catalog in work order and single-batch prompts"
```

---

### Task 2: The agent queues endpoint (Rails)

**Files:**
- Create: `web-app/app/controllers/api/v1/admin/books/agent_queues_controller.rb`
- Modify: `web-app/config/routes.rb` (next to `get "enrichment_queues"`)
- Modify: `web-app/config/api/v1/admin_openapi.yaml` (path + `AdminAgentQueue`, `AdminAgentQueueCollection` schemas; **no `x-mcp` block**, so it is not an MCP tool)
- Modify: `web-app/test/integration/api/v1/admin_contract_coverage_test.rb` (EXERCISES)
- Test: `web-app/test/controllers/api/v1/admin/books/agent_queues_controller_test.rb`

**Interfaces:**
- Consumes: `Services::AgentQueues::Catalog.call(domain:, claims:, default_claims:)` (Task 1).
- Produces: `GET /api/v1/admin/agent_queues` on the books host, scope `books:admin:read`. Query: `claims_per_session` (integer 1..5, default 1) and `claims[<key>]` (integer 1..5 per known key). Anything else invalid is 400 via the existing `invalid!`/`Api::Problem` pattern. Response `{"data": [{"key", "label", "waiting", "scope", "lease_minutes", "batch_limit", "prompt"}]}`.

- [ ] **Step 1: Write the failing controller tests**: 200 with `ApiTokenSecrets::ADMIN_READ` returns 11 rows in the order of Global Constraints with all seven fields; `claims_per_session=6` → 400; `claims[origin]=0` → 400; `claims[nope]=2` → 400; no token → 401; `ApiTokenSecrets::MEMBER` → 403. Add contract-coverage EXERCISES for 200, 400, 401, 403, 429 following the file's existing lambdas.
- [ ] **Step 2:** run `bin/rails test test/controllers/api/v1/admin/books/agent_queues_controller_test.rb test/integration/api/v1/admin_contract_coverage_test.rb` — expected: FAIL (routing error / undocumented response).
- [ ] **Step 3:** implement `AgentQueuesController#index < BaseController` with `require_scopes index: "books:admin:read"`, the route, and the OpenAPI entry (summary "List the agent queues in work order", description naming the fields and the parameters; `x-domain: books`).
- [ ] **Step 4:** run the two test files, then `bin/rails test test/lib/mcp` (the MCP catalog must not gain a tool). Expected: PASS.
- [ ] **Step 5:** `bundle exec standardrb` clean; commit:

```bash
git add web-app/app/controllers/api/v1/admin/books/agent_queues_controller.rb web-app/config/routes.rb web-app/config/api/v1/admin_openapi.yaml web-app/test
git commit -m "Admin API: list the agent queues with single-batch prompts"
```

---

### Task 3: Runner project, config and site client (Python)

**Files:**
- Create: `queue-runner/pyproject.toml`, `queue-runner/uv.lock`, `queue-runner/.python-version` (3.12), `queue-runner/README.md` (one paragraph pointing at the feature doc)
- Create: `queue-runner/src/queue_runner/{__init__,config,site}.py`
- Test: `queue-runner/tests/{conftest,test_config,test_site}.py`

**Interfaces:**
- Produces: `Config` (frozen dataclass): `site_url: str`, `write_token: str`, `merge_token: str`, `concurrency: int = 4`, `usage_threshold: float = 80.0`, `default_claims: int = 1`, `claims: dict[str, int] = {}`, `model: str = "gpt-6.3-astra"`, `reasoning_effort: str = "high"`, `image: str`, `codex_home_volume: str = "queue-runner-codex"`, `memory: str = "4g"`, `cpus: float = 2.0`, `pids_limit: int = 512`, `run_root: Path = ~/queue-runner/runs`, `watch_interval_s: int = 600`. `load_config(path: Path) -> Config` reads TOML; refuses (raises `ConfigError`) a file readable by group or others, a missing token, or values outside the Global Constraints ranges. `Config.token_for(scope: str) -> str`.
- Produces: `QueueInfo` (frozen dataclass) with the seven endpoint fields; `SiteClient(base_url: str, token: str, http: httpx.Client | None = None)`, `.list_queues(default_claims: int, claims: dict[str, int]) -> list[QueueInfo]`; raises `SiteAuthError` on 401/403 and `SiteUnavailable` on 5xx, timeouts and connection errors. The client uses the write token (it has read scope).

- [ ] **Step 1:** `uv init --package queue-runner` layout by hand: dependencies `httpx>=0.27,<1`, `typer>=0.12,<1`, `rich>=13,<15`; dev group `pytest>=8.3,<9`, `ruff>=0.7,<1`, `pytest-httpx>=0.30,<1`; script `queue-runner = "queue_runner.cli:app"`.
- [ ] **Step 2: Failing tests:** `test_load_config_rejects_world_readable`, `test_load_config_defaults` (threshold 80.0, concurrency 4, default_claims 1), `test_load_config_rejects_claims_out_of_range` (6), `test_token_for_scope`; `test_list_queues_parses_rows_in_order`, `test_list_queues_sends_claims_params` (asserts `claims_per_session=1&claims%5Borigin%5D=3`), `test_list_queues_401_raises_auth_error`, `test_list_queues_503_raises_unavailable`.
- [ ] **Step 3:** `cd queue-runner && uv sync --locked && uv run pytest` — expected: FAIL (import errors).
- [ ] **Step 4:** implement `config.py` (tomllib) and `site.py`.
- [ ] **Step 5:** `uv run pytest && uv run ruff check . && uv run ruff format --check .` — expected: PASS, clean. Commit:

```bash
git add queue-runner
git commit -m "Queue runner: project, config and site client"
```

---

### Task 4: Codex in a container: image, session command, events, usage

**Files:**
- Create: `queue-runner/docker/Dockerfile`, `queue-runner/src/queue_runner/codex/{__init__,container,events,usage,report_schema}.py`, `queue-runner/src/queue_runner/codex/report_schema.json`
- Test: `queue-runner/tests/codex/{test_container,test_events,test_usage}.py` (fixtures from Task 0)

**Interfaces:**
- Consumes: `Config`, `QueueInfo` (Task 3).
- Produces: `SessionSpec(session_id: str, queue: QueueInfo, token: str, run_dir: Path)`; `session_argv(cfg: Config, spec: SessionSpec) -> list[str]`; `codex_config_toml(cfg: Config) -> str`; `Report(queue: str, claimed: int, finished: int, skipped: int, unfinished: int, note: str)`; `SessionOutcome(report: Report | None, input_tokens: int, cached_input_tokens: int, output_tokens: int, usage_limited: bool, failed: bool, error: str | None)`; `parse_session(events_path: Path, report_path: Path) -> SessionOutcome`; `Usage(used_percent: float, resets_at: datetime | None, window_minutes: int | None, has_credits: bool)`; `parse_rate_limits(response: dict) -> Usage`; `usage_argv(cfg: Config) -> list[str]` and `read_usage(cfg: Config, run=subprocess.run) -> Usage` (raises `UsageUnavailable`).

- [ ] **Step 1: Failing tests:**
  - `test_session_argv_isolates_the_session`: argv contains `docker run --rm`, `--memory 4g`, `--cpus 2.0`, `--pids-limit 512`, `-v queue-runner-codex:/home/agent/.codex`, a `-v <run_dir>/<session_id>-scratch:/work`, `-e QUEUE_RUNNER_SITE_TOKEN=...`, `--label queue-runner.session=<session_id>`, the image, then `codex exec --json --skip-git-repo-check -m gpt-6.3-astra` with reasoning effort high, `--output-schema`, `-o`, and the Task 0 approval flags; and contains no other `-v` and no `-e` besides the token.
  - `test_codex_config_toml_has_mcp_and_no_subagents`: names the MCP URL `<site_url>/api/mcp/admin`, `bearer_token_env_var = "QUEUE_RUNNER_SITE_TOKEN"`, and the Task 0 sub-agent feature keys set to false.
  - `test_parse_session_ok` (fixture `session_ok.jsonl` + a valid report): `failed` False, report parsed, token sums equal the fixture's `turn.completed` usage totals.
  - `test_parse_session_without_report_is_failure`: missing or invalid report file → `failed` True, `report` None.
  - `test_parse_session_usage_limit`: `session_usage_limit.jsonl` → `usage_limited` True.
  - `test_parse_rate_limits_weekly_window`: fixture `rate_limits.json` → `used_percent` and `resets_at` as recorded.
  - `test_parse_rate_limits_without_window_raises`.
- [ ] **Step 2:** `uv run pytest tests/codex` — expected: FAIL.
- [ ] **Step 3:** implement. Dockerfile per Task 0 step 1 with the pinned Codex version as a build arg default; `report_schema.json` requires all six `Report` fields (integers ≥ 0, `queue` string, `note` string); the runner mounts the schema read-only next to the scratch folder (add that one `-v` to the test's allowed list). `read_usage` runs `codex app-server` in a short-lived container on the volume and speaks JSON-RPC over stdin/stdout (`initialize`, then `account/rateLimits/read`), using the weekly (`windowDurationMins` 10080) window.
- [ ] **Step 4:** `uv run pytest && uv run ruff check . && uv run ruff format --check .` — PASS. Build the image once: `docker build -t queue-runner-codex:<version> queue-runner/docker` — expected: success.
- [ ] **Step 5:** commit:

```bash
git add queue-runner
git commit -m "Queue runner: Codex container, session command, events and usage"
```

---

### Task 5: Scheduler and run loop

**Files:**
- Create: `queue-runner/src/queue_runner/{agent,scheduler,runner}.py`
- Test: `queue-runner/tests/{test_scheduler,test_runner}.py`, `queue-runner/tests/fakes.py`

**Interfaces:**
- Consumes: Tasks 3 and 4.
- Produces: `Agent` Protocol: `start(spec: SessionSpec) -> RunningSession`, `read_usage() -> Usage`; `RunningSession` Protocol: `poll() -> SessionOutcome | None`, `stop() -> None`, `session_id`, `queue_key`. `CodexAgent(cfg: Config)` implements it with `subprocess.Popen(session_argv(...))`, a deadline of `lease_minutes * claims + 10` minutes (kill on expiry → failure), and `docker stop` by label in `stop()`.
- Produces: `next_launches(queues: list[QueueInfo], running: dict[str, int], dropped: set[str], free_slots: int) -> list[QueueInfo]` — pure: picks the first queue in list order with `waiting > 0` not in `dropped`; returns it repeated up to `min(free_slots, ceil(waiting / batch_limit) - running[key])`; a lower queue is never returned while a higher one has `waiting > 0`.
- Produces: `Runner(cfg, site, agent, display, sleep=time.sleep, clock=datetime.now).run(watch: bool) -> RunSummary`; `RunSummary(sessions: list[tuple[SessionSpec, SessionOutcome]], dropped: dict[str, str], usage_start: Usage | None, usage_end: Usage | None, stop_reason: str)`.

Rules the loop implements (from the spec): usage read before each launch round, launch nothing at or above the threshold; a usage-limited outcome stops all launching; two consecutive failures on a queue drop it for the run; two consecutive zero-claim reports on a queue drop it for the pass (cleared at the next `--watch` pass); `SiteAuthError` stops the run naming the token's scope; `SiteUnavailable` retries after 30, 60, 120 s then stops; three consecutive `UsageUnavailable` stop; `KeyboardInterrupt` stops every running session and returns the summary; with no work and nothing running, return (or with `watch`, sleep `watch_interval_s` and start again).

- [ ] **Step 1: Failing tests** with `FakeSite`, `FakeAgent` (scripted outcomes, records starts) and a no-op sleep: `test_next_launches_respects_order`, `test_next_launches_caps_by_batches_and_slots`, `test_lower_queue_waits_for_higher`, `test_run_drains_and_exits`, `test_usage_threshold_blocks_launches` (79.9 launches, 80.0 does not), `test_usage_limited_outcome_stops_launching`, `test_two_failures_drop_queue`, `test_zero_claims_twice_drops_queue`, `test_site_auth_error_stops_run`, `test_site_unavailable_retries_then_stops` (asserts sleeps `[30, 60, 120]`), `test_usage_unreadable_blocks_launches`, `test_interrupt_stops_sessions_and_summarises`, `test_session_gets_token_for_its_scope` (merge-scope queue gets `merge_token`, write-scope gets `write_token`).
- [ ] **Step 2:** `uv run pytest tests/test_scheduler.py tests/test_runner.py` — FAIL.
- [ ] **Step 3:** implement `scheduler.py`, `runner.py`, `agent.py`.
- [ ] **Step 4:** full `uv run pytest`, ruff clean — PASS. Commit:

```bash
git add queue-runner
git commit -m "Queue runner: scheduler and run loop"
```

---

### Task 6: Display, summary, run folder and CLI

**Files:**
- Create: `queue-runner/src/queue_runner/{display,summary,cli}.py`
- Test: `queue-runner/tests/{test_summary,test_cli}.py`

**Interfaces:**
- Consumes: `Runner`, `RunSummary`, `Config`, `read_usage`, `codex_config_toml`.
- Produces: `tokens_per_row(summary: RunSummary) -> dict[str, int]` (input tokens over finished + skipped rows, per queue; queues with no rows omitted); `format_summary(summary: RunSummary) -> str`; typer `app` with commands `run [--watch] [--concurrency N] [--threshold P] [--config PATH]`, `login` (writes `codex_config_toml` into the volume, then runs `codex login --device-auth` interactively in the image), `build-image`, `usage` (prints the weekly window and reset time).

- [ ] **Step 1: Failing tests:** `test_tokens_per_row`, `test_format_summary_lines` (one line per session with queue, finished, skipped, unfinished, report path; a usage line "Codex weekly 34% → 41%, resets <time>"; dropped queues with reasons; when stopped for usage it names the percentage, the reset time and "top up credits or wait"), `test_cli_run_uses_config_overrides` (typer `CliRunner`, `Runner` patched).
- [ ] **Step 2:** run them — FAIL.
- [ ] **Step 3:** implement; `display.py` renders the live table from the spec's sketch with rich `Live` (not unit-tested beyond construction); the run folder is `run_root/<YYYYMMDD-HHMMSS>/` holding `<n>-<queue>.jsonl`, `<n>-<queue>.report.json` and `summary.txt`.
- [ ] **Step 4:** full pytest + ruff — PASS. Commit:

```bash
git add queue-runner
git commit -m "Queue runner: status display, summary and command line"
```

---

### Task 7: Docs and CI

**Files:**
- Create: `docs/features/agent-queue-runner.md` (what it is, the queue order and why, batch sizes, claims per session and the token numbers, the two tokens and what the split protects, the container, usage gate, setup: mint tokens, config file with mode 600, `queue-runner build-image`, `queue-runner login`, first run with `--concurrency 1`)
- Modify: `docs/manifest.yml` (entry, `domains: [books]`, `kind` as neighbours use), `AGENTS.md` (short "The queue runner (`queue-runner/`)" section after the data-sources one: sibling of `web-app/`, run Python commands from it, `uv sync --locked`), `docs/features/mcp-server.md` (one line pointing at the new endpoint), `.github/workflows/ci.yml` (a `queue-runner` job mirroring the data-sources job: `uv sync --locked`, ruff check, ruff format --check, pytest)
- Test: `web-app/test/lint/docs_manifest_test.rb` (existing)

- [ ] **Step 1:** write the docs and the CI job.
- [ ] **Step 2:** `cd web-app && bin/rails test test/lint/docs_manifest_test.rb` — PASS.
- [ ] **Step 3: Full verification:** `cd web-app && bin/rails test` (green, no new warnings) and `bundle exec standardrb`; `cd ../queue-runner && uv sync --locked && uv run pytest && uv run ruff check . && uv run ruff format --check .`.
- [ ] **Step 4:** commit:

```bash
git add docs AGENTS.md .github/workflows/ci.yml
git commit -m "Docs and CI for the agent queue runner"
```

- [ ] **Step 5 (owner, after merge and deploy):** first attended run: `queue-runner run --concurrency 1`, watch one session per queue type finish, read its report, then raise concurrency.
