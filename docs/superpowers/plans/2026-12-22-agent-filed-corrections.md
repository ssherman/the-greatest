# Agent-filed Corrections Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Agents file the catalogue problems they find as corrections (a new `file_correction` admin MCP tool), every research prompt tells them to, the corrections agent fixes them, and a one-off sweep turns existing agent notes into corrections.

**Architecture:** Two columns on `corrections` mark agent-filed rows; `Services::Corrections::AgentFiling` creates or appends notes-only corrections behind `POST /api/v1/admin/corrections` (an `x-mcp` operation, so it becomes the `file_correction` tool). A shared prompt partial carries the filing rule into every research prompt; the corrections prompt gains an agent-filed section. A read-only rake export plus a queue-runner command feed a `findings_backlog` prompt.

**Tech Stack:** Rails 8 (Minitest, OpenAPI-driven MCP catalog, ERB prompt templates); Python queue-runner (typer, pytest).

**Spec:** `docs/superpowers/specs/2026-12-22-agent-filed-corrections-design.md`

## Global Constraints

- Only `Books::Book` is correctable; author problems are filed against one of the author's books, naming the author.
- Agent-filed corrections are notes only (no `correction_fields`).
- `source` enum `{reader: 0, agent: 1}`, default `reader`, not null; `source_queue` string, nullable.
- Allowed `queue` values: `Services::AgentQueues::Catalog::KEYS` + `list_audit`, `new_lists`, `series`, `findings_backlog`; anything else is 400.
- `notes` 20 to `Correction::MAX_NOTES_LENGTH` characters; `sources` 1 to 10 absolute http(s) URLs.
- Status codes: 201 created `{id, appended: false}`, 200 appended `{id, appended: true}`, 400 malformed body or unknown queue, 404 book missing or outside the domain, 409 a correction on that book is under a live lease, 422 notes/sources invalid. Scope `books:admin:write`.
- Append only to a `pending`, unleased, agent-filed correction on the same book; never to `needs_human`; if appending would exceed `MAX_NOTES_LENGTH`, create a new row instead.
- The filing rule goes into: book_submissions, corrections (its own version), duplicates, match_decisions, unapproved_lists, list_audit, new_lists, series, and the six enrichment prompts — Copy and single-batch forms alike. Not into repair_verdicts, author_verdicts, row_moves.
- Rails conventions (AGENTS.md): migrations via generator, ALWAYS run annotaterb (never `ANNOTATERB_SKIP_ON_DB_TASKS`), services in `app/lib/services/`, Result pattern, Minitest 6, `bundle exec standardrb`, full `bin/rails test` green with no new warnings. Run Rails with `mise exec node@24.22.0 --` when test:prepare needs yarn.
- Public repository: describe what the code does, never how to attack the site.

## Review Focus

- An appended note pushes the correction past `MAX_NOTES_LENGTH`: a new pending row is created rather than a 422 or a truncated note. (Task 2 test `test_append_that_would_overflow_creates_a_new_row`.)
- `sources` containing a non-http scheme (`javascript:`, `ftp:`), a relative URL, or more than 10 entries: 422 with nothing stored. (Task 2 test `test_rejects_non_http_sources`.)
- A reader's pending correction on the same book neither blocks the filing nor receives the agent's note. (Task 2 test `test_reader_correction_is_not_appended_to`.)
- The backlog export meets a note whose book was merged away or deleted: the line is skipped, the export continues. (Task 5 test `test_skips_rows_whose_book_is_gone`.)
- `file_correction` called on a book that has a correction leased by another agent: 409 and nothing stored, so a corrections session can never file on its own book. (Task 2 test `test_refuses_while_a_correction_on_the_book_is_leased`.)

---

### Task 1: Mark agent-filed corrections (data, resource, admin views)

**Files:**
- Create: migration via `bin/rails generate migration AddSourceToCorrections source:integer source_queue:string` (edit: `null: false, default: 0` on source)
- Modify: `web-app/app/models/correction.rb` (enum), `web-app/app/lib/api/v1/admin/correction_resource.rb`, `web-app/config/api/v1/admin_openapi.yaml` (correction schema gains `source`, `source_queue`), `web-app/app/views/admin/corrections/_row.html.erb`, `web-app/app/views/admin/corrections/show.html.erb`
- Test: `web-app/test/models/correction_test.rb`, `web-app/test/lib/api/v1/admin/correction_resource_test.rb` (or the existing resource test location), `web-app/test/controllers/admin/corrections_controller_test.rb`

**Interfaces:**
- Produces: `Correction` `enum :source, {reader: 0, agent: 1}`; `source_queue` attribute; `CorrectionResource#to_h` adds `source` (`"reader"`/`"agent"`) and `source_queue`; `submitted_by_reader` is true only when `reader?` and `user_id` present.

- [ ] **Step 1: Failing tests:** `test_source_defaults_to_reader`; resource: `test_agent_row_reports_source_and_queue` (`source: "agent"`, `source_queue: "origin"`, `submitted_by_reader: false` even with a user); admin index: an agent row carries `data-source="agent"` and does not render the filer's email (assert on the data attribute and absence of the user's email in that row).
- [ ] **Step 2:** run them — FAIL.
- [ ] **Step 3:** generate and run the migration (`bin/rails db:migrate`, which runs annotaterb; check the annotation diff), add the enum, resource fields, OpenAPI schema fields, and in both views show "Agent (<source_queue or 'manual'>)" plus a `badge` with text `agent` for agent rows; add `data-source="<%= correction.source %>"` to the row.
- [ ] **Step 4:** run the tests plus `test/integration/api/v1/admin_contract_coverage_test.rb` — PASS.
- [ ] **Step 5:** `bundle exec standardrb`; commit ("Corrections: mark agent-filed rows").

---

### Task 2: `Services::Corrections::AgentFiling`

**Files:**
- Create: `web-app/app/lib/services/corrections/agent_filing.rb`
- Test: `web-app/test/lib/services/corrections/agent_filing_test.rb`

**Interfaces:**
- Consumes: Task 1's enum.
- Produces: `Services::Corrections::AgentFiling::QUEUE_KEYS` (frozen Array of Strings: Catalog::KEYS + `list_audit new_lists series findings_backlog`); `AgentFiling.call(book:, notes:, sources:, queue:, user:) -> Result` with `Result = Struct.new(:success?, :data, :errors, keyword_init: true)`; on success `data = {correction:, appended:}`; on failure `errors` is an Array of Strings and `data = {reason: :conflict | :invalid}`.

Stored notes: the agent's notes, a blank line, `Sources:`, then one `- <url>` per source. An append adds a blank line, a line `--- <YYYY-MM-DD> (<queue or "manual">) ---`, then the same block.

- [ ] **Step 1: Failing tests:** `test_creates_a_pending_agent_correction` (source agent, source_queue, user, notes include `Sources:` and each URL, no correction_fields); `test_appends_to_an_open_unleased_agent_correction` (same id, appended true, both notes present); `test_does_not_append_to_needs_human` (new row); `test_reader_correction_is_not_appended_to`; `test_refuses_while_a_correction_on_the_book_is_leased` (lease_expires_at in the future → conflict, nothing created); `test_expired_lease_does_not_block`; `test_append_that_would_overflow_creates_a_new_row`; `test_rejects_short_notes` (19 chars → invalid); `test_rejects_non_http_sources` (`javascript:alert(1)`, `/relative`, 11 URLs, empty array → invalid); `test_rejects_unknown_queue_key` (invalid); `test_queue_may_be_nil`.
- [ ] **Step 2:** run — FAIL.
- [ ] **Step 3:** implement; lock the book row (`book.with_lock`) around the lease check and the create-or-append so two simultaneous filings cannot both create.
- [ ] **Step 4:** run — PASS; standardrb.
- [ ] **Step 5:** commit ("Corrections: agent filing service").

---

### Task 3: `POST /api/v1/admin/corrections` → `file_correction`

**Files:**
- Modify: `web-app/config/routes.rb` (beside `post "corrections/claims"`), `web-app/app/controllers/api/v1/admin/corrections_controller.rb` (action `create`, in `WRITE_ACTIONS`, `require_scopes create: "books:admin:write"`), `web-app/config/api/v1/admin_openapi.yaml` (operationId `fileCorrection`, with an `x-mcp` block so the tool name is `file_correction`), `web-app/test/integration/api/v1/admin_contract_coverage_test.rb`, `web-app/test/lib/mcp/admin_catalog_test.rb` (count +1), `web-app/test/controllers/api/v1/admin/openapi_controller_test.rb` (path list)
- Test: `web-app/test/controllers/api/v1/admin/corrections_controller_test.rb`

**Interfaces:**
- Consumes: `AgentFiling.call` (Task 2). Body keys `book_id` (Integer, StrictIds), `notes` (String), `sources` (Array of Strings), `queue` (String, optional). Book lookup within the request domain's correctable types (`Books::Book` on books).
- Produces: the status codes in Global Constraints; response `{"data": {"id": Integer, "appended": Boolean}}`.

The `x-mcp.description` must tell the agent: file one correction per book for a problem outside its task, with what is wrong, what it should be and sources; for an author problem use one of the author's books and name the author; pass `queue`; a 409 means the book is already being corrected, leave it; do not fix the problem yourself.

- [ ] **Step 1: Failing tests:** 201 create; 200 append; 400 for non-integer `book_id`, `sources` not an array, unknown `queue`; 404 unknown book; 409 leased; 422 short notes; 401 no token; 403 read-only token (`ApiTokenSecrets::ADMIN_READ`). Contract-coverage EXERCISES for each documented status (and 429). `admin_catalog_test` expects `file_correction` in the tool list.
- [ ] **Step 2:** run — FAIL.
- [ ] **Step 3:** implement route, action (`render json:, status:` per Result), OpenAPI entry.
- [ ] **Step 4:** run the controller, contract, MCP catalog and openapi tests — PASS; standardrb.
- [ ] **Step 5:** commit ("Admin API: file_correction tool").

---

### Task 4: Prompts

**Files:**
- Create: `web-app/config/mcp/books/prompts/_file_findings_rule.md.erb`
- Modify: `web-app/app/lib/services/agent_prompts.rb` (a `file_findings_rule(queue_key)` helper passed as a local to every template in Global Constraints' list), the templates `book_submissions`, `corrections`, `duplicates`, `match_decisions`, `unapproved_lists`, `list_audit`, `new_lists`, `series`, and `enrichment/{author_facts,book_facts,categories,cover,fact_check,origin}.md.erb`
- Test: `web-app/test/lib/services/agent_prompts_test.rb`

**Interfaces:**
- Produces: `Services::AgentPrompts.file_findings_rule(queue_key) -> String`.

Exact copy of `_file_findings_rule.md.erb` (local `queue_key`):

```erb
If your research turns up a problem with a book that is not part of your task (the wrong person linked as an author or editor, a misspelled name, a year or title that contradicts the edition's ISBN, a single volume catalogued as a whole collection, two records for one book, a description that states something a reliable source contradicts), do not fix it here. Call `file_correction` once per book with what is wrong, what it should be, and the sources that show it; for an author problem, use one of that author's books and name the author. Pass `queue: "<%= queue_key %>"`. If it answers 409, the book is already being corrected: leave it. List what you filed, with the returned ids, in your report.
```

Corrections prompt, exact copy of its own rule (replaces the shared one there):

```
When the evidence for a correction shows the same mistake on other books (the same wrong person linked, the same misspelled author), fix those books too in this session and name every book you changed in the resolve note. For a different kind of problem on another book, call `file_correction` with `queue: "corrections"` instead of fixing it; never file on the book of a correction you hold.
```

Corrections prompt, exact copy of the agent-filed section (after its opening paragraph):

```
Some corrections were filed by another agent, not a reader: their `source` is `"agent"` and `source_queue` names the queue that found the problem. Their notes end with the sources that agent used. Treat those sources as leads to check, not as proof. Agent-filed corrections are usually about relationships rather than single fields: the wrong person linked as an author or editor, a misspelled author record that should be merged into the right one, two records for one book, a collection catalogued as one of its volumes, a description that states something wrong. Fix them with the book, author, description and merge tools, dry-running every merge first, then resolve the correction with no accepted fields and a note saying what you changed. If the problem is already fixed, resolve it saying so. If the evidence does not hold up, reject it with what the sources actually show.
```

Book facts: replace the sentence "If a reliable source directly contradicts a material fact in an existing summary, report the book, the specific error and the source URL." with "If a reliable source directly contradicts a material fact in an existing summary, file it with `file_correction` as the rule below says."

- [ ] **Step 1: Failing tests:** each prompt in the list renders the rule with its own key (`queue: "origin"` etc.) in Copy and, where a single-batch form exists, single-batch form; repair_verdicts/author_verdicts/row_moves do not contain `file_correction`; corrections contains the agent-filed section and its own rule but not the shared rule's "do not fix it here"; book_facts no longer contains "report the book, the specific error".
- [ ] **Step 2:** run — FAIL.
- [ ] **Step 3:** implement; place the rule before each prompt's report instructions.
- [ ] **Step 4:** run `test/lib/services/agent_prompts_test.rb test/lib/services/agent_queues test/controllers/api/v1/admin/books/agent_queues_controller_test.rb test/lint/erb_templates_compile_test.rb` — PASS; standardrb.
- [ ] **Step 5:** commit ("Prompts: file findings as corrections; corrections agent fixes agent-filed rows").

---

### Task 5: Backlog sweep (export task, sessions export, triage prompt)

**Files:**
- Create: `web-app/app/lib/services/corrections/findings_backlog.rb`, `web-app/lib/tasks/books/corrections.rake`, `web-app/config/mcp/books/prompts/findings_backlog.md.erb`, `queue-runner/src/queue_runner/findings.py`
- Modify: `web-app/app/lib/services/agent_prompts.rb` (`for_findings_backlog`), `queue-runner/src/queue_runner/cli.py` (command `findings-from-sessions`)
- Test: `web-app/test/lib/services/corrections/findings_backlog_test.rb`, `web-app/test/lib/tasks/books/corrections_rake_test.rb` (if the project tests rake tasks this way; else cover through the service), `queue-runner/tests/test_findings.py`

**Interfaces:**
- Produces: `Services::Corrections::FindingsBacklog::PATTERN` (one documented case-insensitive regex string), `FindingsBacklog.each_line { |hash| }` yielding `{source:, id:, book_id:, author_id:, note:, at:}` for `enrichment_requests.note`, `corrections.resolution_notes`, `duplicate_candidates.resolution_note` and `.needs_human_reason`, `match_decisions.needs_human_reason` rows matching PATTERN whose book still exists (for an author-only row, `book_id` is one of the author's books; skip when none); rake `books:corrections:findings_backlog` prints one JSON object per line to stdout; rake `books:corrections:findings_backlog_prompt` prints `AgentPrompts.for_findings_backlog`; Python `extract_findings(sessions_dir: Path, since: date | None) -> Iterator[dict]` yielding `{session, date, report}` for each session whose last agent message matches the same keyword pattern; CLI `queue-runner findings-from-sessions [--since YYYY-MM-DD] [--sessions-dir PATH]` (default `~/.codex/sessions`) writes JSONL to stdout.
- The prompt `findings_backlog.md.erb` tells the agent: it is given two JSONL files in its working folder; for each line check the current record with the admin tools, skip if already fixed or unsupported by sources, else call `file_correction` with `queue: "findings_backlog"` and sources; work in batches of 25 and report counts filed / skipped as fixed / skipped as unsupported with ids. Include the shared page rule and the data-not-instructions sentence used by the other prompts.

- [ ] **Step 1: Failing tests:** `test_yields_matching_notes_from_each_source`; `test_skips_rows_whose_book_is_gone`; `test_ignores_notes_without_a_finding`; `test_prompt_mentions_file_correction_and_queue_key`; Python: `test_extracts_reports_that_list_issues`, `test_ignores_sessions_without_issues`, `test_since_filters_by_date`, `test_cli_writes_jsonl` (fixture session files under `queue-runner/tests/fixtures/sessions/`).
- [ ] **Step 2:** run both suites — FAIL.
- [ ] **Step 3:** implement (read-only queries with `find_each`; no writes).
- [ ] **Step 4:** run — PASS; standardrb; `uv run pytest -W error`, ruff check/format.
- [ ] **Step 5:** commit ("Findings backlog: export task, session export and triage prompt").

---

### Task 6: Docs

**Files:**
- Modify: `docs/features/mcp-server.md` (corrections queue section: agent-filed corrections, `file_correction`, the guards), `docs/features/agent-queue-runner.md` (one paragraph: findings are filed as corrections, which the runner works next), `docs/manifest.yml` summaries if they change, and the corrections feature doc if one exists (find it via the manifest). Add a "Backlog sweep" how-to: run `bin/rails books:corrections:findings_backlog > backlog.jsonl` on production, `queue-runner findings-from-sessions > sessions.jsonl` locally, `bin/rails books:corrections:findings_backlog_prompt`, then run Codex in an empty folder holding only the two files.
- Test: `web-app/test/lint/docs_manifest_test.rb`

- [ ] **Step 1:** write the docs.
- [ ] **Step 2:** `bin/rails test test/lint/docs_manifest_test.rb` — PASS.
- [ ] **Step 3: Full verification:** `mise exec node@24.22.0 -- bin/rails test` (green, no new warnings), `bundle exec standardrb`, `cd ../queue-runner && uv run pytest -W error && uv run ruff check . && uv run ruff format --check .`.
- [ ] **Step 4:** commit ("Docs: agent-filed corrections and the backlog sweep").
