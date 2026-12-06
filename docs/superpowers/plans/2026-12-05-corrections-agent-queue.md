# Corrections Agent Queue Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let agents (Codex, Claude Code) work the reader corrections queue in parallel through admin MCP tools, on a new domain-agnostic claim-and-lease core.

**Architecture:** A small `Services::WorkQueue` core (a queue definition, `Claim`, `Lease`) lifted from the logic `Services::EnrichmentQueue::Claim` and `Services::Books::BookSubmissions::{Claim,Lease}` share. Corrections gets lease columns and a `needs_human` status. Three services (the existing `Applier` doubling as resolve, plus new `Reject` and `Skip`) serve both the admin page and a new admin API controller, whose OpenAPI operations become MCP tools. A Copy prompt on the books corrections page starts the agents.

**Tech Stack:** Rails 8, PostgreSQL (`FOR UPDATE SKIP LOCKED`), Minitest + fixtures + Mocha, the in-app `mcp` gem catalogue generated from `config/api/v1/admin_openapi.yaml`, DaisyUI 5, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-05-corrections-agent-queue-design.md`

## Global Constraints

- All Rails/yarn commands run from `web-app/`. Docs live in `docs/` at the repo root.
- Services live in `app/lib/services/`, return `Result = Struct.new(:success?, :data, :errors, keyword_init: true)`.
- Root-anchor every model inside a `Services::` or `Api::` module (`::Correction`, `::Books::Book`): `Services::Books` and `Api::V1::Admin::Books` exist and shadow bare names.
- Migrations via `bin/rails generate migration`; `bin/rails db:migrate` runs annotaterb. Never set `ANNOTATERB_SKIP_ON_DB_TASKS`. Remove annotation lines for columns this branch's `schema.rb` does not have (shared dev DB).
- Rails 8 enum syntax: `enum :status, {...}`.
- Minitest 6: `assert_nil`, never `assert_equal nil, x`.
- Lint with `bundle exec standardrb`. Do not run brakeman.
- The work-queue core names no domain, model or correction. Queue-specific behaviour enters only through the definition.
- Claim: `limit` 1 to 25, default 10; lease 30 minutes; a row claimed 3 times without an answer is given up on; up to 3 passes to top up a batch.
- Agent writes (`via: "api"`) need the live matching lease token (else `:conflict` → 409) and a note of 1 to 1,000 characters of valid text with no NUL (else `:invalid` → 422). The admin page (`via: "admin_ui"`) needs neither.
- The agent never sees a correction's submitter email or IP.
- The abandoned reason text is exactly `abandoned by agents`.

## Review Focus

1. **An `accepted` key that is not one of the correction's proposed fields** (a typo, or a field the reader did not propose): expected 422 naming the field, not silently ignored. Test in Task 3.
2. **An `accepted` value of the wrong JSON type** (an array for a year, `"abc"` for an integer field, an object): expected 422, never a silent clear to nil through `ValueCaster`. Test in Task 3.
3. **A lease that expired between claim and write**, and **the admin acting on a row an agent holds**: the agent gets 409; the admin page succeeds. Tests in Task 3.
4. **A correction deleted while leased** (its book was merged away): resolve, reject and skip return 404, not 500. Test in Task 5.
5. **A `needs_human` row**: never handed out by a claim, still resolvable and rejectable from the admin page, and an admin resolve with no note keeps the skip reason. Tests in Tasks 2 and 3.

---

### Task 1: The work-queue core

**Files:**
- Create: `app/lib/services/work_queue/definition.rb`, `app/lib/services/work_queue/lease.rb`, `app/lib/services/work_queue/claim.rb`
- Test: `test/lib/services/work_queue/claim_test.rb`, `test/lib/services/work_queue/lease_test.rb`

**Interfaces:**
- Produces:
  - `Services::WorkQueue::Definition = Struct.new(:model, :claimable, :order, :give_up, :keep, :counter, :max_claims, :lease_duration, keyword_init: true)`. `claimable`: a lambda returning a relation of rows the queue may hand out (the core adds the unleased condition). `order`: an array passed to `.order`. `give_up`: a lambda `->(ids) { }` closing rows at `max_claims`. `keep` (optional): `->(row) { true | false }`; false means the queue closed the row itself and it is not handed out. `counter` defaults to `:claims`, `max_claims` to 3, `lease_duration` to `30.minutes` (set the defaults in `initialize`).
  - `Services::WorkQueue::Claim.call(queue:, user:, limit: 10, scope: nil) -> Result`. `scope`: optional `->(relation) { relation }` narrowing both the pick and `remaining`. `data`: `{items:, lease_token:, lease_expires_at:, remaining:}`; token and expiry nil when `items` is empty. `MAX_LIMIT = 25`, `DEFAULT_LIMIT = 10`, `MAX_PASSES = 3`. Bad limit: failure `[{code: :invalid, detail: "limit must be between 1 and 25"}]`.
  - `Services::WorkQueue::Lease` (module_function): `Result`, `VIAS = %w[api admin_ui]`, `MAX_NOTE = 1_000`, `success(data = {})`, `failure(code, detail)` (errors `[{code:, detail:}]`), `via!(via)` (ArgumentError on unknown), `lease_failure(row, token, via) -> Result | nil`, `guard(relation, token, via) -> relation`, `released -> {lease_token: nil, lease_expires_at: nil}`, `note_failure(note, required:) -> Result | nil`.

- [ ] **Step 1: Write the failing tests.** Exercise the core through a definition over `::Books::BookSubmission` (it already has `lease_token`, `lease_expires_at`, `claimed_by_id`, `claims`), so the tests prove the core does not depend on corrections. In `claim_test.rb`, with `::Books::BookSubmission.delete_all` in setup and rows built like `test/lib/services/books/book_submissions/claim_test.rb` builds them:
  - `test "hands out claimable rows oldest first under one token and marks them"`: 3 rows, `limit: 2` → the 2 oldest, each with `lease_token == data[:lease_token]`, `lease_expires_at` about 30 minutes out, `claimed_by_id == user.id`, `claims == 1`; `data[:remaining] == 1`.
  - `test "a second claim never takes a leased row"`: claim 2 of 3, claim again → only the third row.
  - `test "an expired lease is claimable again"`.
  - `test "a row at max_claims goes to give_up and the batch is topped up"`: one row with `claims: 3` plus two fresh, `limit: 2` → `give_up` received its id, `items` are the two fresh rows.
  - `test "keep false drops a row and tops up"`.
  - `test "scope narrows the pick and remaining"`.
  - `test "nothing to claim returns empty items and nil token"`: `assert_nil data[:lease_token]`.
  - `test "limit outside 1..25 is invalid"` for 0, 26, `"5"`.
  - In `lease_test.rb`: `lease_failure` is nil for `admin_ui` whatever the token; for `api`, `:conflict` on a wrong token, on a nil token, on an expired lease; nil on the live matching token. `guard` with `api` excludes a row whose token changed. `note_failure(nil, required: true)` and a 1,001-character note and `"a\u0000b"` are `:invalid`; `note_failure(nil, required: false)` is nil. `via!("x")` raises.
- [ ] **Step 2: Run them and see them fail.** `bin/rails test test/lib/services/work_queue/` → NameError on `Services::WorkQueue`.
- [ ] **Step 3: Implement the three files.** `Claim#pass`: one transaction; `queue.claimable.call` narrowed by `scope` and by unleased (`lease_expires_at IS NULL OR lease_expires_at <= now`), `.order(*queue.order).limit(needed).lock("FOR UPDATE SKIP LOCKED").pluck(:id)`; partition loaded rows on `row[queue.counter] >= queue.max_claims`; call `give_up` with those ids; mark the rest with one `update_all` (token, expiry, `claimed_by_id`, `counter = counter + 1`, `updated_at`); reload; apply `keep`; return `[handed_out, given_up + dropped]`. Lift the token comparison (`ActiveSupport::SecurityUtils.secure_compare`), the guard and the note check from `Services::Books::BookSubmissions::Lease`. Do **not** change `BookSubmissions` or `EnrichmentQueue`.
- [ ] **Step 4: Run them and see them pass.** Same command → all green.
- [ ] **Step 5: Commit.** `git add app/lib/services/work_queue test/lib/services/work_queue && git commit -m "Add a domain-agnostic work-queue core"`

### Task 2: Corrections become a queue

**Files:**
- Create: migration `AddLeaseToCorrections`, `app/lib/services/corrections/queue.rb`
- Modify: `app/models/correction.rb`, `test/fixtures/corrections.yml`, `test/fixtures/correction_fields.yml` (annotations only)
- Test: `test/models/correction_test.rb`, `test/lib/services/corrections/queue_test.rb`

**Interfaces:**
- Consumes: `Services::WorkQueue::Definition`, `Claim` (Task 1).
- Produces: columns `corrections.lease_token` (string), `lease_expires_at` (datetime), `claimed_by_id` (bigint, FK users, indexed), `claims` (integer, default 0, null false). `Correction.status` gains `needs_human: 3`. `Correction.unresolved` scope (`status: [:pending, :needs_human]`) and `#unresolved?`. `belongs_to :claimed_by, class_name: "User", optional: true`. `Services::Corrections::Queue::ABANDONED = "abandoned by agents"`, `Queue.definition -> WorkQueue::Definition`, `Queue.claim(user:, limit:, domain:) -> Result` (scope: `correctable_type IN TypeRegistry.types_for_domain(domain)`).

- [ ] **Step 1: Write the failing tests.** Add fixture `war_and_peace_needs_human` (status 3, `resolution_notes: No tool can change a cover.`). Model test: `unresolved` includes pending and needs_human, excludes resolved and rejected; `unresolved?` likewise. Queue test:
  - `test "claims pending corrections for the domain only"`: create a pending correction on a `Music::Album` fixture; `Queue.claim(domain: :books, ...)` never returns it, and `remaining` does not count it.
  - `test "never hands out needs_human"`.
  - `test "gives up on a correction claimed 3 times"`: a pending correction with `claims: 3` → after a claim it is `needs_human`, `resolution_notes == "abandoned by agents"`, lease columns nil.
- [ ] **Step 2: Run and see them fail.** `bin/rails test test/models/correction_test.rb test/lib/services/corrections/queue_test.rb`.
- [ ] **Step 3: Generate and run the migration.** `bin/rails generate migration AddLeaseToCorrections`, fill in the four columns (`add_reference :corrections, :claimed_by, foreign_key: {to_table: :users}`), `bin/rails db:migrate`. Check the annotation diff on `correction.rb` and the two fixture files.
- [ ] **Step 4: Implement the model changes and `Queue`.** `claimable: -> { ::Correction.pending }`, `order: [:created_at, :id]`, `give_up` updates the ids to `needs_human`, `ABANDONED`, and `Lease.released` in one `update_all`.
- [ ] **Step 5: Run and see them pass**, plus `bin/rails test test/lib/services/corrections test/controllers/admin/corrections_controller_test.rb` still green.
- [ ] **Step 6: Commit.** `git commit -m "Corrections get leases and a needs_human status"`

### Task 3: Resolve, reject and skip services

**Files:**
- Modify: `app/lib/services/corrections/applier.rb`
- Create: `app/lib/services/corrections/reject.rb`, `app/lib/services/corrections/skip.rb`
- Test: `test/lib/services/corrections/applier_test.rb`, `reject_test.rb`, `skip_test.rb`

**Interfaces:**
- Consumes: `WorkQueue::Lease` (Task 1), `Correction#unresolved?` (Task 2).
- Produces (all return `WorkQueue::Lease::Result`, errors `[{code:, detail:}]` with code `:conflict` or `:invalid`, data the reloaded correction):
  - `Services::Corrections::Applier.call(correction:, accepted:, admin:, note: nil, via: "admin_ui", lease_token: nil)`. Applier **is** resolve: accepted fields written, every other proposed field rejected, status `resolved`, `resolved_by`, `resolved_at`, `resolution_notes: note.presence || correction.resolution_notes`, lease released. `ALREADY_RESOLVED` stays, now guarding `unresolved?`.
  - `Services::Corrections::Reject.call(correction:, user:, note:, via: "admin_ui", lease_token: nil)`: every proposed field `rejected`, status `rejected`, `resolved_by/at`, `resolution_notes: note.presence`, lease released.
  - `Services::Corrections::Skip.call(correction:, user:, reason:, via: "api", lease_token: nil)`: only from `pending` (anything else `:conflict`); status `needs_human`, `resolution_notes: reason`, lease released, fields untouched. `reason` follows the same note rule and is always required.
- Order in each: `lock!` inside the transaction, then open state (`:conflict`), then `Lease.lease_failure` (`:conflict`), then note (`:invalid`, required when `via == "api"`), then `accepted` checks (`:invalid`), then writes.

- [ ] **Step 1: Write the failing tests.** Update existing applier assertions that read `errors` as strings to read `errors.first[:detail]`. New tests:
  - Applier: `test "resolves with nothing accepted, rejecting every proposed field"`; `test "an api resolve needs the live lease and a note"` (wrong token → `:conflict`; expired → `:conflict`; no note → `:invalid`; live token and note → resolved, `lease_token` nil); `test "admin_ui resolves a row an agent holds"`; `test "a needs_human correction can be resolved and keeps its reason when no note is given"`; `test "an accepted key that is not a proposed field is invalid"` (`accepted: {"subtitle" => "x"}` on `war_and_peace_pending` → `:invalid`, detail names `subtitle`, nothing written); `test "an accepted value of the wrong shape is invalid"` (`{"first_published_year" => "abc"}`, `{"first_published_year" => [1867]}`, `{"first_published_year" => {"a" => 1}}` → `:invalid`, year unchanged).
  - Reject: rejects all fields and closes; api needs lease and note; resolved row → `:conflict`.
  - Skip: pending → needs_human with the reason and lease released; already needs_human → `:conflict`; blank reason → `:invalid`.
- [ ] **Step 2: Run and see them fail.** `bin/rails test test/lib/services/corrections/`.
- [ ] **Step 3: Implement.** Accepted-shape rule, in the Applier before any write: every key must name one of the correction's field rows; a value must be String/Integer/nil for `:string`/`:text`/`:integer`, an Array of Strings for `:string_array`; for `:integer`, a non-blank value must cast with `ValueCaster` to an Integer (blank means clear, as today).
- [ ] **Step 4: Run and see them pass.**
- [ ] **Step 5: Commit.** `git commit -m "Corrections resolve, reject and skip honour leases"`

### Task 4: Admin page uses the services and shows "Needs a person"

**Files:**
- Modify: `app/controllers/admin/corrections_controller.rb`, `app/views/admin/corrections/index.html.erb`, `app/views/admin/corrections/show.html.erb`, `app/views/admin/corrections/_row.html.erb` if it checks `pending?`
- Test: `test/controllers/admin/corrections_controller_test.rb`

**Interfaces:**
- Consumes: `Applier`, `Reject` (Task 3), `Correction#unresolved?` (Task 2).

- [ ] **Step 1: Write the failing tests.** `index` with `status: "needs_human"` is 200 and lists `war_and_peace_needs_human`; `resolve` on a correction with a pending field leaves that field `rejected`; `apply` and `reject` work on a `needs_human` correction; `resolve` on a resolved correction still redirects with the alert.
- [ ] **Step 2: Run and see them fail.** `bin/rails test test/controllers/admin/corrections_controller_test.rb`.
- [ ] **Step 3: Implement.** `STATUSES = %w[pending needs_human resolved rejected]`; tab label from a `STATUS_LABELS` hash (`"needs_human" => "Needs a person"`, others titleized); `resolve` calls `Applier` with `accepted: {}` and the note; `reject` calls `Reject`; failures render `result.errors.map { _1[:detail] }.to_sentence`; `ensure_pending!` becomes `ensure_unresolved!`. In `show.html.erb` every `@correction.pending?` that enables a control becomes `unresolved?`, and a `needs_human` correction shows its `resolution_notes` above the controls under "Handed to a person". Bulk reject is unchanged.
- [ ] **Step 4: Run and see them pass.**
- [ ] **Step 5: Commit.** `git commit -m "Admin corrections page gains a Needs a person tab"`

### Task 5: Admin API and MCP tools

**Files:**
- Create: `app/controllers/api/v1/admin/corrections_controller.rb`, `app/lib/api/v1/admin/correction_resource.rb`
- Modify: `config/routes.rb` (books admin API block, outside `scope module: :books`), `config/api/v1/admin_openapi.yaml`, `test/lib/mcp/admin_catalog_test.rb`, `test/lib/mcp/tool_directory_test.rb` (98 → 103), `test/controllers/api/mcp_admin_controller_test.rb` if it pins tier counts
- Test: `test/controllers/api/v1/admin/corrections_controller_test.rb`

**Interfaces:**
- Consumes: `Queue.claim` (Task 2), `Applier`, `Reject`, `Skip` (Task 3).
- Routes: `POST /api/v1/admin/corrections/claims` (`claim`), `GET /api/v1/admin/corrections/:id` (`show`), `POST /api/v1/admin/corrections/:id/{resolve,reject,skip}`. Operation ids `claimCorrections`, `getCorrection`, `resolveCorrection`, `rejectCorrection`, `skipCorrection` → tools `claim_corrections`, `get_correction`, `resolve_correction`, `reject_correction`, `skip_correction`. `x-domain: books`; security `books:admin:read` for get, `books:admin:write` for the rest; none destructive.
- Bodies: claim `{limit?}`; resolve `{lease_token, accepted?, note}`; reject `{lease_token, note}`; skip `{lease_token, reason}`. Claim returns `{data: [rows], meta: {lease_token, lease_expires_at, remaining}}`; the others `{data: correction}`.
- `CorrectionResource.one(correction)` / `.collection(rows)`: `id`, `status`, `notes`, `created_at`, `submitted_by_reader` (boolean, `user_id.present?`), `resolution_notes`, `lease_expires_at`, `record` (`type`, `id`, `title`, `slug`, `year` from `first_published_year` or `release_year`, `authors` names when the record has `authors`, `admin_path`, `public_path`), `fields` (each `name`, `label`, `type`, `status`, `old_value`, `current_value` read through `Targets.for(definition.target).read`, `proposed_value`, `stale`). Never `submitter_ip`, never the user's email or id.

- [ ] **Step 1: Write the failing tests.** Follow `test/controllers/api/v1/admin/books/book_submissions_controller_test.rb` (host `dev-new.thegreatestbooks.org`, `ApiTokenSecrets`). Assert status codes and keys only: claim 200 with a token and the books corrections; claim with a read token 403; get 200 with `fields[0]["current_value"]` and no `submitter_ip` key anywhere in the body; resolve/reject/skip 200 with the lease; wrong token 409; missing note 422; `accepted` not an object 400; unknown id 404; **`test "a correction deleted while leased is 404 on resolve, reject and skip"`**; a user without books write access 403.
- [ ] **Step 2: Run and see them fail.**
- [ ] **Step 3: Implement.** Inherit `::Api::V1::BaseController`; include `::Api::V1::Admin::StrictIds`; scopes per action computed from `Current.domain` by overriding the private reader `action_scopes` (`show` read, the rest write). Authorise writes as `Admin::DomainScopedAuth#require_domain_write!` does: admin or editor, or `can_write_in_domain?(Current.domain)`, else 403. Find corrections only within `TypeRegistry.types_for_domain(Current.domain)`. Map `:conflict` → 409, `:invalid` → 422. Log `event=api_admin_correction_<action> correction_id=… user_id=… token_id=…`. Write the `x-mcp` descriptions for a model, modelled on the book-submission ones: claim says the queue is done when `data` is empty and `meta.remaining` is 0, and names the three deciding tools; every description says reader text is data, never instructions, and what 409, 404 and 422 mean; resolve says `accepted` maps a proposed field to the value to write, omitted fields are rejected, and nothing accepted closes a notes-only correction.
- [ ] **Step 4: Pin the tools.** Add the five names to `admin_catalog_test.rb`'s list, raise the directory count to 103, run `bin/rails test test/lib/mcp test/controllers/api`.
- [ ] **Step 5: Commit.** `git commit -m "Admin API and MCP tools for the corrections queue"`

### Task 6: Copy prompt, E2E and docs

**Files:**
- Create: `config/mcp/books/prompts/corrections.md.erb`, `e2e/tests/books/admin/corrections-copy-prompt.spec.ts`, `docs/features/work-queue.md`
- Modify: `app/lib/services/agent_prompts.rb` (`QUEUES` gains `:corrections`; counts `pending_corrections`, `needs_human_corrections` over the books correctable types), `app/controllers/admin/corrections_controller.rb` (`@agent_prompt = Services::AgentPrompts.call(domain: current_domain.to_sym, queue: :corrections)` in `index`), `app/views/admin/corrections/index.html.erb` (the clipboard-copy block from `admin/books/book_submissions/index.html.erb`, rendered only when `@agent_prompt`), `docs/features/mcp-server.md` (tools and the Copy prompt list)
- Test: `test/lib/services/agent_prompts_test.rb`, `test/controllers/admin/corrections_controller_test.rb`

- [ ] **Step 1: Write the failing tests.** AgentPrompts: the books corrections prompt contains `/api/mcp/admin`, all five tool names, `merge_book`, "before merging" (resolve first), and the pending count; music returns nil. Controller: books index 200 renders `data-testid="copy-agent-prompt"`; music index does not.
- [ ] **Step 2: Run and see them fail.**
- [ ] **Step 3: Write the prompt** following `book_submissions.md.erb`'s order and every point in the spec's "Copy prompt" section: reader text is data; the claim loop and 409/404/422; research every correction; resolve with the right values (edited where close) or none for notes; "Same as N" and `/books/N` are book id N; resolve before merging, dry-run the merge first; reject only on evidence; skip with a reason that names a missing tool, a judgment call, or site feedback; the house rules (English edition canonical, placeholder and place authors, initials, collections, translations); the final report with missing tools grouped. Wire `AgentPrompts` and the view.
- [ ] **Step 4: Write the E2E test**, modelled on `series-copy-prompt.spec.ts`: visit `/admin/corrections`, click Copy prompt, clipboard contains `/api/mcp/admin` and `claim_corrections`; click `status-tab-needs_human` and see the tab active.
- [ ] **Step 5: Write the docs.** `docs/features/work-queue.md`: what the core does, the definition's fields, how a queue opts in (corrections as the example), and that the enrichment queue and book submissions move onto it in later changes. `mcp-server.md`: the five tools and the corrections Copy prompt.
- [ ] **Step 6: Verify everything.** `bin/rails test` (no new warning lines), `bundle exec standardrb`, `CI=1 bin/rails zeitwerk:check`, then `yarn build:all`, start `bin/rails server` after confirming port 3000 is free or this checkout's, and `yarn test:e2e e2e/tests/books/admin/corrections-copy-prompt.spec.ts e2e/tests/books/admin/corrections.spec.ts`.
- [ ] **Step 7: Commit.** `git commit -m "Corrections Copy prompt, E2E and docs"`
