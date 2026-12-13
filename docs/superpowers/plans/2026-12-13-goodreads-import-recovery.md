# Goodreads Import Recovery Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A deploy, crash or lost wake-up never leaves a member's Goodreads import stuck: the import is handed back on Sidekiq shutdown, and a 10-minute sweep re-queues quiet runs, resumes waiting imports and re-requests lost Goodreads fetches.

**Architecture:** `Books::Goodreads::RunImportJob` rescues `Sidekiq::Shutdown`, sets the import back to `queued` and re-raises (the `RankingConfigurations::RefreshJob` pattern). A running import touches its `updated_at` as it progresses. A new service, `Services::Books::GoodreadsImports::RecoverImports`, run by a new cron job every 10 minutes, does the sweep, sharing the "edition waited too long" rule and the "fetch or settle" dispatch with `VerifyUnverifiedJob`.

**Tech Stack:** Rails 8, Sidekiq 8.1 + sidekiq-cron (`config/schedule.yml`), Minitest + Mocha, fixtures.

**Spec:** `docs/superpowers/specs/2026-12-13-goodreads-import-recovery-design.md`

## Global Constraints

- All Rails commands run from `web-app/` in this worktree: `/home/shane/dev/the-greatest/.claude/worktrees/goodreads-import-recovery/web-app`.
- Generate the job with `bin/rails generate sidekiq:job books/goodreads/recover_imports` (never `generate job`, never hand-create it).
- Services use the Result pattern: `Result = Struct.new(:success?, :data, :errors, keyword_init: true)`.
- `recover_after`: 30 minutes, in `config.x.goodreads_imports`. Sweep cron: `"*/10 * * * *"`.
- Only `member` imports are swept (that includes finishing-legacy imports, which are `member`). Replay imports never are.
- The sweep never runs the rest of `VerifyUnverifiedJob` (re-checking every unverified provisional book).
- Every hand-over is a conditional `update_all`; a recovery path never starts a second run beside a live one.
- No new column, no migration. No Playwright test (nothing a member or admin sees changes).
- Before claiming done: `bin/rails test` and `bundle exec standardrb` clean, with no new warning lines.

## Review Focus

- A shutdown that lands after the import completed, failed or was rejected must leave that state alone (Task 1 test).
- Two sweeps overlapping, or a sweep running twice in a row, must queue one run, not two (Task 3 test).
- A run that is slow but alive (a busy Open Library retry, a large parse) must never be taken over: the heartbeat moves within each edition and every 250 parsed rows, and the sweep waits 30 minutes (Task 2 and Task 3 tests).
- A rejected import still in progress must not be revived by the sweep (Task 3 test).
- A finishing-legacy import (member source, `finishes_legacy_import_id` set) must be recovered like an upload (Task 3 test).

---

### Task 1: Hand the import back on shutdown

**Files:**
- Modify: `app/sidekiq/books/goodreads/run_import_job.rb`
- Test: `test/sidekiq/books/goodreads/run_import_job_test.rb`
- Test: `test/lib/services/books/goodreads_imports/run_import_test.rb`

**Interfaces:**
- Produces: `Books::Goodreads::RunImportJob::HANDED_BACK = %w[parsing resolving writing].freeze`, the statuses a shutdown returns to `queued`. Task 3 uses the same three statuses for "a run in progress" and should reference this constant.

- [ ] **Step 1: Write the failing job tests** in `run_import_job_test.rb`:

```ruby
%w[parsing resolving writing].each do |status|
  test "a shutdown while #{status} hands the import back as queued and re-raises" do
    import = books_goodreads_imports(:regular_user_import)
    import.update_columns(status: ::Books::GoodreadsImport.statuses[status])
    ::Services::Books::GoodreadsImports::RunImport.stubs(:call).raises(::Sidekiq::Shutdown)

    assert_raises(::Sidekiq::Shutdown) { Books::Goodreads::RunImportJob.new.perform(import.id) }
    assert_equal "queued", import.reload.status
  end
end

%w[complete failed verifying].each do |status|
  test "a shutdown leaves a #{status} import as it is" do
    import = books_goodreads_imports(:regular_user_import)
    import.update_columns(status: ::Books::GoodreadsImport.statuses[status])
    ::Services::Books::GoodreadsImports::RunImport.stubs(:call).raises(::Sidekiq::Shutdown)

    assert_raises(::Sidekiq::Shutdown) { Books::Goodreads::RunImportJob.new.perform(import.id) }
    assert_equal status, import.reload.status
  end
end
```

- [ ] **Step 2: Write the failing end-to-end test** in `run_import_test.rb`, using its existing `start` and `cached_row` helpers:

```ruby
test "an import handed back by a shutdown mid-resolve completes on the pushed-back run" do
  import = start(goodreads_csv(cached_row(@book)))
  ResolveImport.stubs(:call).raises(::Sidekiq::Shutdown)

  assert_raises(::Sidekiq::Shutdown) { ::Books::Goodreads::RunImportJob.new.perform(import.id) }
  assert_equal "queued", import.reload.status
  assert_equal 1, import.rows.count

  ResolveImport.unstub(:call)
  ::Books::Goodreads::RunImportJob.new.perform(import.id)

  import.reload
  assert_equal ["complete", 1, 1], [import.status, import.rows.count, import.matched_count]
end
```

Also pin that the existing rescue never swallows a shutdown:

```ruby
test "a shutdown passes through the run without failing the import" do
  import = start(goodreads_csv(cached_row(@book)))
  ResolveImport.stubs(:call).raises(::Sidekiq::Shutdown)

  assert_raises(::Sidekiq::Shutdown) { RunImport.call(import: import) }
  assert_equal ["resolving", nil], import.reload.slice(:status, :error).values
end
```

- [ ] **Step 3: Run the tests to verify they fail**

Run: `bin/rails test test/sidekiq/books/goodreads/run_import_job_test.rb test/lib/services/books/goodreads_imports/run_import_test.rb`
Expected: the three hand-back tests and the end-to-end test FAIL (status stays `parsing`/`resolving`/`writing`). The pass-through test and the "leaves as it is" tests may already pass; that is fine.

- [ ] **Step 4: Implement the hand-back in `RunImportJob#perform`**

Wrap the `RunImport.call` in `rescue ::Sidekiq::Shutdown`: `::Books::GoodreadsImport.where(id: import.id, status: HANDED_BACK).update_all(status: queued, updated_at: Time.current)`, then `raise`. Update the class comment: why (the pushed-back copy only claims from `queued`), and that it follows `RankingConfigurations::RefreshJob`.

- [ ] **Step 5: Run the tests to verify they pass**

Run: same command as Step 3. Expected: all PASS.

- [ ] **Step 6: Commit**

```bash
git add app/sidekiq/books/goodreads/run_import_job.rb test/sidekiq/books/goodreads/run_import_job_test.rb test/lib/services/books/goodreads_imports/run_import_test.rb
git commit -m "Goodreads import: hand the import back as queued when Sidekiq shuts down mid-run"
```

---

### Task 2: Heartbeat while a run progresses

**Files:**
- Modify: `app/lib/services/books/goodreads_imports/resolve_import.rb`
- Modify: `app/lib/services/books/goodreads_imports/parse_rows.rb`
- Test: `test/lib/services/books/goodreads_imports/resolve_import_test.rb`
- Test: `test/lib/services/books/goodreads_imports/parse_rows_test.rb`

**Interfaces:**
- Produces: while a run is in `parsing` or `resolving`, `books_goodreads_imports.updated_at` moves after every edition resolved and every `ParseRows::HEARTBEAT_EVERY = 250` rows written. Task 3 reads `updated_at` as "last progress".

- [ ] **Step 1: Write the failing tests**

In `resolve_import_test.rb` (its setup builds `@import` and `parse`):

```ruby
test "each edition resolved moves the import's updated_at" do
  parse(WAR_AND_PEACE, QUIET_YEAR)
  @import.update_column(:updated_at, 2.hours.ago)
  touches = 0
  ::Books::GoodreadsImport.any_instance.stubs(:touch).with { touches += 1 }.returns(true)

  ResolveImport.call(import: @import)

  assert_equal 2, touches
end
```

In `parse_rows_test.rb`:

```ruby
test "a long file moves the import's updated_at every HEARTBEAT_EVERY rows" do
  rows = Array.new(ParseRows::HEARTBEAT_EVERY * 2 + 1) { |i| {"Book Id" => (95_000_000 + i).to_s, "Title" => "Heartbeat #{i}", "Author" => "Anna Brenner"} }
  touches = 0
  ::Books::GoodreadsImport.any_instance.stubs(:touch).with { touches += 1 }.returns(true)

  ParseRows.call(import: @import, rows: goodreads_rows(*rows))

  assert_equal 2, touches
end
```

Check `parse_rows_test.rb`'s setup for the name of its import and helper before writing; adapt the receiver, not the assertion.

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bin/rails test test/lib/services/books/goodreads_imports/resolve_import_test.rb test/lib/services/books/goodreads_imports/parse_rows_test.rb`
Expected: the two new tests FAIL with `touches` 0.

- [ ] **Step 3: Implement**

- `ResolveImport#call`: `@import.touch` after each `resolve(edition)`, including a failed one (a failed edition is progress too). A one-line comment: the recovery sweep reads `updated_at` as the run's heartbeat.
- `ParseRows`: `HEARTBEAT_EVERY = 250`; `@import.touch` after each 250th row written (count rows written in this call, not row numbers). Same comment.

- [ ] **Step 4: Run the tests to verify they pass**

Run: same as Step 2. Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add app/lib/services/books/goodreads_imports/resolve_import.rb app/lib/services/books/goodreads_imports/parse_rows.rb test/lib/services/books/goodreads_imports/resolve_import_test.rb test/lib/services/books/goodreads_imports/parse_rows_test.rb
git commit -m "Goodreads import: a running import touches updated_at as it progresses"
```

---

### Task 3: The recovery sweep

**Files:**
- Create (generator): `app/sidekiq/books/goodreads/recover_imports_job.rb`, `test/sidekiq/books/goodreads/recover_imports_job_test.rb`
- Create: `app/lib/services/books/goodreads_imports/recover_imports.rb`
- Test: `test/lib/services/books/goodreads_imports/recover_imports_test.rb`
- Modify: `app/models/books/goodreads_edition.rb` (one scope), `app/sidekiq/books/goodreads/fetch_page_job.rb` (one class method), `app/sidekiq/books/goodreads/verify_unverified_job.rb` (use both), `config/initializers/goodreads_imports.rb`, `config/schedule.yml`
- Modify: `docs/features/goodreads-import.md` ("Member import" → "The run")

**Interfaces:**
- Consumes: `Books::Goodreads::RunImportJob::HANDED_BACK` (Task 1); `updated_at` as heartbeat (Task 2).
- Produces:
  - `Books::GoodreadsEdition.waiting_too_long` scope: `verification_pending` with `updated_at` older than `daily_fetch_cap * fetch_interval` seconds + 1 hour. It replaces `VerifyUnverifiedJob#stuck`; move `STUCK_MARGIN` with it (as `Books::GoodreadsEdition::WAIT_MARGIN = 1.hour`).
  - `Books::Goodreads::FetchPageJob.request(goodreads_book_ids)`: for each id, `SettleEditionsJob.perform_async` when a conclusive page is cached, else `FetchPageJob.perform_async`. It replaces the loop in `VerifyUnverifiedJob#perform`.
  - `Services::Books::GoodreadsImports::RecoverImports.call(now: Time.current)` → `Result` with `data: {requeued: [import ids], fetches: [goodreads_book_ids]}`.
  - `Books::Goodreads::RecoverImportsJob#perform` (no args), `queue: :default, retry: 0`, calls `RecoverImports.call`.
  - `config.x.goodreads_imports.recover_after = 30.minutes.to_i`.

- [ ] **Step 1: Generate the job**

Run: `bin/rails generate sidekiq:job books/goodreads/recover_imports`
Expected: creates `app/sidekiq/books/goodreads/recover_imports_job.rb` and its test.

- [ ] **Step 2: Write the failing service tests** in `recover_imports_test.rb` (`include GoodreadsImportHelper`; stub `::Books::Goodreads::RunImportJob.stubs(:perform_async)`, `FetchPageJob`/`SettleEditionsJob` per test with `expects`):

```ruby
def import_in(status, updated_at:, **attributes)
  ::Books::GoodreadsImport.create!(user: users(:editor_user), status: status, **attributes)
    .tap { |import| import.update_column(:updated_at, updated_at) }
end

test "a run quiet for longer than recover_after is handed back and queued once" do
  import = import_in(:resolving, updated_at: 31.minutes.ago)
  ::Books::Goodreads::RunImportJob.expects(:perform_async).with(import.id).once

  RecoverImports.call
  RecoverImports.call

  assert_equal "queued", import.reload.status
end

test "a run that progressed recently is left alone" do
  import = import_in(:resolving, updated_at: 29.minutes.ago)
  ::Books::Goodreads::RunImportJob.expects(:perform_async).never

  RecoverImports.call
  assert_equal "resolving", import.reload.status
end

test "only parsing, resolving and writing are recovered; queued, verifying and finished imports are not" do
  # one import per status in %w[queued verifying complete failed], each updated 2.hours.ago, each on its own user
  # (the one-in-progress index allows one in-progress import per user)
  # assert RunImportJob.perform_async never called with any of them, statuses unchanged
end

test "a replay import is never recovered" do
  import = import_in(:resolving, updated_at: 2.hours.ago, source: :legacy_replay, legacy_import_id: 999_001)
  ::Books::Goodreads::RunImportJob.expects(:perform_async).never

  RecoverImports.call
  assert_equal "resolving", import.reload.status
end

test "a rejected import is never recovered" do
  import = import_in(:resolving, updated_at: 2.hours.ago, review_status: :rejected)
  ::Books::Goodreads::RunImportJob.expects(:perform_async).never

  RecoverImports.call
end

test "a finishing-legacy import is recovered like an upload" do
  import = import_in(:writing, updated_at: 2.hours.ago, finishes_legacy_import_id: 999_002)
  ::Books::Goodreads::RunImportJob.expects(:perform_async).with(import.id).once

  RecoverImports.call
end

test "resumes verifying imports with nothing left to wait for" do
  ::Services::Books::GoodreadsImports::RunImport.expects(:resume_waiting).with

  RecoverImports.call
end

test "requests a page for an edition a member import has waited on too long, and only for those" do
  import = import_in(:verifying, updated_at: 1.minute.ago)
  late = goodreads_edition(goodreads_book_id: 96_000_001, verification: :pending)
  late.update_column(:updated_at, 8.hours.ago)
  recent = goodreads_edition(goodreads_book_id: 96_000_002, verification: :pending)
  recent.update_column(:updated_at, 2.hours.ago)
  orphan = goodreads_edition(goodreads_book_id: 96_000_003, verification: :pending)
  orphan.update_column(:updated_at, 8.hours.ago)
  [late, recent].each_with_index { |edition, i| import.rows.create!(row_number: i + 1, goodreads_edition: edition) }
  ::Books::Goodreads::FetchPageJob.expects(:request).with([96_000_001])

  RecoverImports.call
end
```

Write the "only parsing, resolving and writing" test out in full; the comment above says what it must contain. If `import.rows.create!` needs more attributes, take them from `GoodreadsImportRow`'s validations, not by loosening them.

- [ ] **Step 3: Write the failing job, scope and dispatch tests**

- `recover_imports_job_test.rb`: `RecoverImports.expects(:call)` when performed; `get_sidekiq_options["queue"].to_s == "default"`; and the schedule entry exists: `YAML.load_file(Rails.root.join("config/schedule.yml")).values.any? { |job| job["class"] == "Books::Goodreads::RecoverImportsJob" && job["cron"] == "*/10 * * * *" }`.
- `verify_unverified_job_test.rb`: the existing tests must pass unchanged after the refactor; add none.
- A test for `FetchPageJob.request` in `fetch_page_job_test.rb`: a cached id goes to `SettleEditionsJob.perform_async`, an uncached one to `FetchPageJob.perform_async`.
- A test for `GoodreadsEdition.waiting_too_long` in the model test (create `test/models/books/goodreads_edition_test.rb` only if missing): an edition pending 8 hours is in; one pending 2 hours is out; one `not_needed` 8 hours old is out.

- [ ] **Step 4: Run the tests to verify they fail**

Run: `bin/rails test test/lib/services/books/goodreads_imports/recover_imports_test.rb test/sidekiq/books/goodreads/ test/models/books/goodreads_edition_test.rb`
Expected: the new tests FAIL (uninitialized constant `RecoverImports`, undefined `request`, undefined `waiting_too_long`); existing tests PASS.

- [ ] **Step 5: Implement**

- `GoodreadsEdition.waiting_too_long` and `FetchPageJob.request` as in Interfaces; switch `VerifyUnverifiedJob` to them (its `limit` and ordering stay as they are).
- `RecoverImports#call`, in this order:
  1. Quiet runs: `::Books::GoodreadsImport.member.where(status: RunImportJob::HANDED_BACK).where.not(review_status: :rejected).where(updated_at: ...(now - recover_after))`. For each, `update_all(status: queued, updated_at: now)` on `id`, its current `status` and its current `updated_at`; `RunImportJob.perform_async(id)` only when that returns 1. Collect the ids.
  2. `RunImport.resume_waiting`.
  3. Lost fetches: `goodreads_book_id`s of `GoodreadsEdition.waiting_too_long` editions that rows of an in-progress (`GoodreadsImport::IN_PROGRESS`) member import name, distinct; `FetchPageJob.request(ids)` when any.
  The class comment says why each step exists (the three cases in the spec's "Why").
- `RecoverImportsJob#perform` calls it. `sidekiq_options queue: :default, retry: 0`.
- `config/initializers/goodreads_imports.rb`: `recover_after: 30.minutes.to_i`, with a comment that no single edition comes close, so a live run is never taken over.
- `config/schedule.yml`: entry `goodreads_import_recovery`, class `Books::Goodreads::RecoverImportsJob`, cron `"*/10 * * * *"`, description "Hand back member Goodreads imports a deploy or crash left stuck, and resume ones whose wake-up was lost".

- [ ] **Step 6: Run the tests to verify they pass**

Run: same as Step 4. Expected: all PASS.

- [ ] **Step 7: Update the docs**

`docs/features/goodreads-import.md`, "Member import" → "The run": add the shutdown hand-back and the 10-minute sweep (its three steps, `recover_after`), and replace "the verify sweep resumes any whose resume was lost" with the sweep. Check the `docs/manifest.yml` entry for this doc still fits; change it only if not.

- [ ] **Step 8: Full verification**

Run: `bin/rails test` then `bundle exec standardrb`
Expected: 0 failures, 0 errors, no warning lines beyond the two known upstream sources; standardrb no offenses.

- [ ] **Step 9: Commit**

```bash
git add app/ config/ test/ ../docs/features/goodreads-import.md
git commit -m "Goodreads import: a 10-minute sweep recovers stuck runs, lost wake-ups and lost fetches"
```
