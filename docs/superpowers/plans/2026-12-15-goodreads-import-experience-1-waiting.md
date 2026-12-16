# Goodreads Import Experience, Part 1: Wait for Goodreads — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A member import never creates a book Goodreads has not confirmed; it waits, takes turns in the lookup line, retries by itself, and can be rejected at any time.

**Architecture:** Waiting state moves onto the edition (asked or not, ask again when) and the row (how often it failed). One service asks for lookups, at most 50 per import; `FetchPageJob` settles an edition only on a real answer and otherwise puts it back to waiting. The 10-minute recovery sweep is the safety net for everything that waits on time.

**Tech Stack:** Rails 8, PostgreSQL, Sidekiq, Redis (`Books::Goodreads::FetchGate`), Minitest + Mocha.

**Spec:** `docs/superpowers/specs/2026-12-15-goodreads-import-experience-design.md`, sections "Never create a book…", "A joke file…", "Nothing fails quietly", "Long imports…", "Things that must change with it". Saving in batches (part 2) and the pages and email (part 3) get their own plans after this merges.

## Global Constraints

- Run Rails commands from `web-app/`. Services live in `app/lib/services/books/goodreads_imports/`, and return `Result = Struct.new(:success?, :data, :errors, keyword_init: true)`.
- Inside `Services::Books` write `::Books::…` for models.
- **Do not change** `DataImporters::Books::Book::Finder`, `Books::Goodreads::Agreement`, `CreateBook`, or anything under `goodreads_replay/`, `goodreads_rebuild/`, `goodreads_reimport/`. Their tests must pass unmodified.
- Values: 50 lookups in the line per import; 3 failed lookup days; 4 matching tries (the first plus 3, after 10 minutes, 2 hours, 22 hours); 3 run retries (after 10 minutes, 1 hour, 6 hours); stop rule 25 answers and 80%; run slice 5 minutes; stuck after 2 hours. All go in `config/initializers/goodreads_imports.rb`.
- CI has no Redis. Any test that reaches `FetchGate` uses `Books::OpenLibrary::FakeRedis`. Sidekiq runs inline in tests: stub the jobs a test does not mean to run.
- Generate the migration with `bin/rails generate migration`; commit the annotaterb output with it, minus lines for columns this branch's `schema.rb` lacks.
- Existing Postgres-error behaviour stays: `ActiveRecord::StatementInvalid` and `ConnectionNotEstablished` re-raise.
- Before each commit: `bundle exec standardrb` and the task's tests. Before the PR: full `bin/rails test`.

## Review Focus

1. Two readers import the same unknown book at once and one gives up on it: the other keeps waiting and still gets it (Task 3).
2. The deploy lands while editions are already waiting the old way: they are neither asked for twice at once nor forgotten (Task 1).
3. Goodreads blocks us for two days: nothing is counted against any book, and no jobs spin meanwhile (Tasks 2, 3).
4. The last waiting book of an import is set aside: the import completes instead of waiting for ever (Task 3).
5. An admin rejects an import at the moment a lookup creates one of its books: the book does not survive (Task 7).

---

### Task 1: State for waiting

**Files:**
- Create: `db/migrate/*_add_waiting_state_to_books_goodreads_imports.rb`
- Modify: `app/models/books/goodreads_edition.rb`, `goodreads_import.rb`, `goodreads_import_row.rb`, `config/initializers/goodreads_imports.rb`
- Test: `test/models/books/goodreads_edition_test.rb`, `goodreads_import_test.rb`, `goodreads_import_row_test.rb`

**Interfaces — Produces:**
- `books_goodreads_editions`: `lookup_requested_at` (datetime: in the line since; nil = not asked), `lookup_after` (datetime: do not ask before). Partial index on `lookup_requested_at` where `verification = 1`.
- `books_goodreads_import_rows`: `lookup_failures`, `match_failures` (integer, default 0, not null), `retry_at` (datetime).
- `books_goodreads_imports`: `run_failures` (integer, default 0, not null), `retry_at` (datetime), `lookups` (integer, default 0, not null).
- `GoodreadsImport`: `enum :lookups, {open: 0, stopped: 1, forced: 2}, prefix: true`; `waiting?` (any row `awaiting_goodreads` or `awaiting_match`); new `stuck?(now = Time.current)`.
- `GoodreadsImportRow`: outcome `unchecked: 5`; scopes `awaiting_goodreads` (pending, edition `verification_pending`) and `awaiting_match` (pending, `retry_at` present, edition has no `resolved_at` and is not `verification_pending`; nothing sets `retry_at` before Task 5); `MEMBER_STATUS_LABELS[:unchecked] = "Couldn't check with Goodreads"`, returned by `member_status`.
- `GoodreadsEdition.waiting_too_long` reads `lookup_requested_at` instead of `updated_at`.
- Config keys: `lookups_in_line: 50`, `lookup_failure_limit: 3`, `match_retry_delays: [10.minutes, 2.hours, 22.hours]`, `run_retry_delays: [10.minutes, 1.hour, 6.hours]`, `stop_after_answers: 25`, `stop_miss_share: 0.8`, `run_slice: 5.minutes` (durations stored with `.to_i`).

`stuck?` is true when the import is in progress, `updated_at` is older than `stuck_after`, it is not `verifying` with `waiting?`, and `retry_at` is not in the future.

- [ ] **Step 1: Write the failing tests**

```ruby
test "stuck means no progress for stuck_after, whenever it started" do
  import = create_import(status: :resolving, started_at: 3.days.ago)
  assert_not import.stuck?
  import.update_column(:updated_at, 3.hours.ago)
  assert import.stuck?
end

test "an import waiting for Goodreads or for a retry is never stuck" do
  waiting = create_import(status: :verifying)
  waiting.rows.create!(row_number: 1, goodreads_edition: goodreads_edition(verification: :pending))
  waiting.update_column(:updated_at, 3.days.ago)
  assert_not waiting.stuck?
  waiting.rows.sole.update!(outcome: :unchecked)
  assert waiting.reload.stuck?
  waiting.update_columns(status: 0, retry_at: 1.hour.from_now)
  assert_not waiting.reload.stuck?
end

test "waiting_too_long counts from when the page was asked for, and ignores editions not asked for" do
  late = goodreads_edition(verification: :pending, lookup_requested_at: 14.hours.ago)
  goodreads_edition(verification: :pending, lookup_requested_at: 8.hours.ago, title: "B")
  goodreads_edition(verification: :pending, title: "C").update_column(:updated_at, 3.days.ago)
  assert_equal [late], Books::GoodreadsEdition.waiting_too_long.to_a
end
```

Also one test per row scope: a row in it, and for each clause a row that fails only that clause.

- [ ] **Step 2: Run them** — `bin/rails test test/models/books/goodreads_*_test.rb`. Expected: errors on unknown columns and scopes.
- [ ] **Step 3: Write the migration.** In `up`, after adding the columns, backfill so editions waiting at deploy count as already asked for: `UPDATE books_goodreads_editions SET lookup_requested_at = updated_at WHERE verification = 1`.
- [ ] **Step 4: Implement the model and config changes.** Run `bin/rails db:migrate`; check the backfill on the dev database by comparing `verification_pending.count` with `verification_pending.where.not(lookup_requested_at: nil).count` (equal).
- [ ] **Step 5: Run the model tests, and fix the older tests that set `updated_at` for waiting** (`recover_imports_test.rb`, `verify_unverified_job_test.rb`) to set `lookup_requested_at`. `RecoverImports#request_lost_pages` now restarts the wait with `lookup_requested_at: @now`. Expected: PASS.
- [ ] **Step 6: Commit** — `Goodreads import: state for waiting on lookups and retries`

### Task 2: Take turns in the lookup line

**Files:**
- Create: `app/lib/services/books/goodreads_imports/request_lookups.rb`, its test
- Modify: `resolve_edition.rb` (`await_verification`), `resolve_import.rb`, `recover_imports.rb`, `app/sidekiq/books/goodreads/settle_editions_job.rb`, `test/support/goodreads_import_helper.rb`

**Interfaces:**
- Consumes: Task 1 columns, `rows.awaiting_goodreads`.
- Produces: `RequestLookups.call(import:, gate: nil) -> Result`, `data: {requested: [goodreads_book_id, …]}`. Test helper `stub_fetch_gate(**config) -> FetchGate`, on `FakeRedis`, called by `stub_resolution_services`.

Behaviour of `RequestLookups`:
1. Nothing for an import that is not in progress, is rejected, or is `lookups_stopped?`.
2. Nothing while `gate.reopens_at` is present (blocked, or the day is spent).
3. Under `import.with_lock`: count the distinct `goodreads_book_id`s the import awaits that have `lookup_requested_at`. Take the next ones that do not, whose `lookup_after` is nil or past, by edition id, up to 50 in total.
4. Set `lookup_requested_at: now, lookup_after: nil` on every pending edition of those ids, then `FetchPageJob.request(ids)` in `ActiveRecord.after_all_transactions_commit`.

Callers: `ResolveImport` after each `:pending` outcome; `SettleEditionsJob` after settling, for every in-progress import with rows on that id; `RecoverImports` for every in-progress member import. `await_verification` no longer queues a fetch, and clears both lookup columns when it sets an edition pending.

- [ ] **Step 1: Write the failing tests** in `request_lookups_test.rb`

```ruby
test "asks for 50 at most, and for more as those are answered" do
  editions = waiting_editions(60)
  assert_equal 50, RequestLookups.call(import: @import).data[:requested].size
  assert_empty RequestLookups.call(import: @import).data[:requested]
  editions.first(10).each { |edition| edition.update!(verification: :verified) }
  assert_equal editions.last(10).map(&:goodreads_book_id), RequestLookups.call(import: @import).data[:requested]
end

test "two editions of one Goodreads id are one lookup" # one id requested, both editions marked
test "an id another import already asked for is counted, not asked for again"
test "asks for nothing while Goodreads blocks us or the day is spent" # gate.block!, then a cap of 1 already reserved; lookup_requested_at stays nil
test "an edition told to wait is asked for only once its time has come" # lookup_after 1.hour.from_now, then travel 61.minutes
test "a finished, rejected or stopped import asks for nothing"
test "nothing is queued when the surrounding transaction rolls back"
```

And in `recover_imports_test.rb`: `"asks for lookups for every running member import"`; in `settle_editions_job_test.rb`: `"a settled edition makes room for the import's next lookup"`.

- [ ] **Step 2: Run them.** Expected: `NameError: uninitialized constant RequestLookups`.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `bin/rails test test/lib/services/books/goodreads_imports test/sidekiq/books/goodreads`. Expected: PASS. Tests asserting that `ResolveEdition` queues the fetch move to asserting the edition is pending with no `lookup_requested_at`.
- [ ] **Step 5: Commit** — `Goodreads import: each import takes 50 places in the lookup line`

### Task 3: Wait instead of creating unconfirmed books

**Files:**
- Create: `set_aside.rb`, `no_usable_answer.rb` (services) and their tests
- Modify: `app/sidekiq/books/goodreads/fetch_page_job.rb`, `settle_editions_job.rb`, `settle_edition.rb`, `run_import.rb`, `write_library.rb`

**Interfaces:**
- Consumes: `RequestLookups`, Task 1 state.
- Produces:
  - `SetAside.call(rows:, detail:) -> Result`. `rows` is a relation of pending rows. They become `unchecked` with `outcome_detail: detail`. Each of their waiting editions then goes to another in-progress import that still has pending rows on it (`pending_import`), or is released as `SettleEdition#release` does.
  - `NoUsableAnswer.call(editions:) -> Result`. Adds 1 to `lookup_failures` on the editions' pending rows, sets aside rows that reach 3 (detail `"could not be checked with Goodreads"`), and puts editions still waiting back with `lookup_requested_at: nil, lookup_after: 24.hours.from_now`.
  - `GoodreadsEdition.postpone_lookup(goodreads_book_id, until_time)`: the same put-back, with nothing counted.

`FetchPageJob` after this task:

| What happened | Action |
|---|---|
| Page found, not found, or already cached | `SettleEditionsJob` |
| Turn refused, or the page was `:blocked` | postpone to `gate.reopens_at`, or 10 minutes when nil |
| `:fetcher_down` | postpone 1 hour |
| `:unavailable`, tries 1 and 2 | back through the line, as now |
| `:unavailable` on try 3, or `:unparseable` | `NoUsableAnswer`, then `RunImport.resume_waiting(goodreads_book_id:)` |

`SettleEdition` with no page never creates: after the recheck, settled and release checks it returns `done(:waiting)`. An edition whose settling raises goes to `NoUsableAnswer` after its error is recorded. `RunImport#waiting?` and `resume_waiting` use `import.waiting?`. In `WriteLibrary#settle_unwritable_rows`, the last branch marks rows `unchecked` instead of `failed`.

- [ ] **Step 1: Write the failing tests**

```ruby
# settle_edition_test.rb, replacing "with no page the book is created unverified, for the sweep"
test "with no page nothing is created and the edition keeps waiting" do
  edition = waiting_edition
  assert_no_difference(["::Books::Book.count", "::Books::Author.count"]) do
    assert_equal :waiting, SettleEdition.call(edition: edition, page: nil).data[:outcome]
  end
  assert edition.reload.verification_pending?
end

# no_usable_answer_test.rb
test "the third failed day sets the row aside and lets the edition go" do
  edition, row = waiting(@import)
  3.times { NoUsableAnswer.call(editions: ::Books::GoodreadsEdition.where(id: edition.id)) }
  assert_equal ["unchecked", "could not be checked with Goodreads"], row.reload.slice(:outcome, :outcome_detail).values
  assert_equal [true, nil, nil], [edition.reload.verification_not_needed?, edition.resolved_at, edition.pending_import_id]
end

test "another reader who has waited less keeps waiting, and owns the book that comes" do
  edition, first = waiting(@import)
  2.times { NoUsableAnswer.call(editions: ::Books::GoodreadsEdition.where(id: edition.id)) }
  second = @other_import.rows.create!(row_number: 1, goodreads_edition: edition)
  NoUsableAnswer.call(editions: ::Books::GoodreadsEdition.where(id: edition.id))
  assert_equal %w[unchecked pending], [first.reload.outcome, second.reload.outcome]
  assert_equal [true, @other_import.id], [edition.reload.verification_pending?, edition.pending_import_id]
end
```

In `fetch_page_job_test.rb`, one test per table row, each asserting `SettleEditionsJob` is never queued without an answer, plus:
- `"a block counts against no book, however long it lasts"`: block, perform, travel 2 days, block again, perform; `lookup_failures` is 0.

In `run_import_test.rb`:
- `"an import whose last waiting book is set aside completes"`: the outcome is `:complete` and the row `unchecked`.
- `"a set-aside row is not written when its edition settles later for someone else"`.

- [ ] **Step 2: Run them.** Expected: failures showing books created and `SettleEditionsJob` queued.
- [ ] **Step 3: Implement.** Tests elsewhere that used `page: nil` to get a created book pass a `goodreads_page` instead; what they assert stays.
- [ ] **Step 4: Run** `bin/rails test test/lib/services/books test/sidekiq/books/goodreads`. Expected: PASS, replay, rebuild and re-import tests unmodified.
- [ ] **Step 5: Commit** — `Goodreads import: wait for Goodreads instead of creating unconfirmed books`

### Task 4: Stop a joke file

**Files:**
- Create: `stop_lookups.rb` (service), its test, and `test/lib/services/books/goodreads_imports/joke_file_test.rb`
- Modify: `settle_editions_job.rb`, `resolve_import.rb`, `rerun.rb`, `app/views/admin/books/goodreads_imports/show.html.erb`

**Interfaces:**
- Consumes: `SetAside`.
- Produces: `StopLookups.call(import:) -> Result`, `data: {stopped: Boolean}`. Called after each settle, and after each `:pending` or `:parked` outcome in `ResolveImport`, before `RequestLookups`.

Rule, over the import's distinct editions: `misses` = parked; `answered` = misses + created with `verification_verified`; `matched` = matched. Stop when the import is in progress (so never in `DryRun`), `lookups_open?`, `answered >= 25`, `misses >= 0.8 * answered` and `misses > matched`. Stopping sets `lookups: :stopped` and sets aside every `awaiting_goodreads` row with detail `"lookups stopped: too few of this file's books are on Goodreads"`. For an import already stopped, the call sets aside whatever has started waiting since.

`Rerun` also accepts a `complete` import that is `lookups_stopped?`: it sets `lookups: :forced`, `review_status: :pending`, `reviewed_by` and `reviewed_at` nil. For every import it reruns, `unchecked` rows go back to pending along with the failed ones, with `error`, `retry_at` and both failure counts cleared, and `run_failures` is 0.

- [ ] **Step 1: Write the failing tests**

```ruby
test "stops at 25 answers when 20 of them found nothing" # 19 misses of 25: not stopped; 20 of 25: stopped
test "a real library with a few dead pages is not stopped" # 25 misses, 26 matched: not stopped
test "real books first do not get a joke file through" # 25 verified, then misses: stopped at the 100th miss
test "stopping sets aside what waits, keeps what matched, and asks for nothing more"
test "rerunning a stopped import looks everything up, without the rule, and approves the confirmed books"
```

`joke_file_test.rb` runs a 30-row export of invented titles and authors with valid ISBN-13s through `RunImport`, `FetchPageJob` and `SettleEditionsJob`, with `FetchPage` stubbed, once per case: every page not found; every page about another book; blocked; day's cap spent; unparseable on 3 days. Each case asserts no change in `::Books::Book.count`, `::Books::Author.count`, `::Identifier.count` and `WorkflowRun.count`.

- [ ] **Step 2: Run them.** Expected: `uninitialized constant StopLookups`; the joke-file cases already pass except where they need the stop, so break one on purpose (make `SettleEdition` create without a page) and confirm they fail, then restore it.
- [ ] **Step 3: Implement.** The admin page shows Rerun for a stopped import.
- [ ] **Step 4: Run** the goodreads_imports tests and `test/controllers/admin/books/goodreads_imports_controller_test.rb`. Expected: PASS.
- [ ] **Step 5: Commit** — `Goodreads import: stop looking up a file Goodreads does not know`

### Task 5: Retry by itself

**Files:** Modify `resolve_import.rb`, `run_import.rb`, `recover_imports.rb` and their tests.

**Interfaces — Produces:** `ResolveImport` resolves only editions that still need it: pending rows whose edition is unsettled, not `verification_pending`, and whose `retry_at` is nil or past. `RunImport::Unreadable < ArgumentError`.

- **A failed match:** rows get the error (as now), `match_failures + 1`, and `retry_at` from `match_retry_delays`. The 4th failure goes to `SetAside` with detail `"could not be matched"`, error kept. Success clears `error` and `retry_at`. The import waits in `verifying` (`waiting?` covers `awaiting_match`), and `RunImportJob.perform_in` is queued for the earliest `retry_at`.
- **A failed run:** up to 3 times, `fail!` sets `status: :queued`, `run_failures + 1`, `retry_at`, keeps `error`, queues `RunImportJob.perform_in`, and sends no email. The 4th fails as now. `Unreadable` fails at once. `finish` clears `retry_at`.
- **The sweep** queues a run for `verifying` imports with a row whose `retry_at` is past, and for `queued` ones whose own `retry_at` is past.

- [ ] **Step 1: Write the failing tests**

```ruby
test "a match that fails once is tried again and the book is imported" # first run :verifying, row pending with retry_at 10 minutes out; travel; second run :complete, row applied
test "a match that keeps failing is set aside after four tries, and the import completes"
test "a row waiting for its retry is not tried again before its time"
test "a run that fails is queued again, with no email, and fails for good the fourth time" # assert_enqueued_emails 0, then 1
test "an unreadable file fails at once"
test "the sweep runs imports whose retry is due, and no others"
```

- [ ] **Step 2: Run them.** Expected: the first run completes with a failed row; the failed run emails at once.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** the goodreads_imports tests. Expected: PASS.
- [ ] **Step 5: Commit** — `Goodreads import: retry failed matches and failed runs`

### Task 6: Five-minute runs

**Files:** Modify `resolve_import.rb`, `run_import.rb` and their tests.

**Interfaces — Produces:** `ResolveImport.call(import:, finder: nil, importer: …, deadline: nil)`, `data[:finished]` false when it stopped at the deadline with editions left. `DryRun` passes no deadline.

When not finished, `RunImport` moves the import `resolving → queued`, queues `RunImportJob.perform_async`, and returns outcome `:handed_back`. A run skips parsing when `rows_count` is positive (`ParseRows` sets it last).

- [ ] **Step 1: Write the failing tests**

```ruby
test "a run past its slice hands the import back and the next run carries on" # 3 editions, finder stub travels 3 minutes each; run 1 :handed_back with 2 resolved, run 2 :complete; finder called 3 times in all
test "a handed-back import does not read its file again" # ExportFile.expects(:parse).never on the second run
test "at least one edition is resolved per run, however slow"
```

- [ ] **Step 2: Run them.** Expected: one run resolves everything.
- [ ] **Step 3: Implement**, checking the deadline after each edition with `Time.current`.
- [ ] **Step 4: Run** the goodreads_imports tests. Expected: PASS.
- [ ] **Step 5: Commit** — `Goodreads import: long imports give way every five minutes`

### Task 7: Reject at any point

**Files:**
- Create: `delete_created.rb` (service), its test
- Modify: `revert.rb`, `recover_imports.rb`, `app/views/admin/books/goodreads_imports/show.html.erb`

**Interfaces — Produces:** `DeleteCreated.call(import:) -> Result`, `data: {book_ids:, author_ids:}`: `Revert#delete_books` and `#delete_authors`, moved. `Revert` calls it. `RecoverImports` calls it for member imports rejected in the last 24 hours, which removes anything a lookup or run created while the rejection was being saved.

`Revert` drops the in-progress refusal. `close!` fails a running import with error `"rejected while running"`. The Reject button shows for every member import not already rejected.

- [ ] **Step 1: Write the failing tests**

```ruby
test "an import can be rejected while it runs and while it waits" # :resolving and :verifying, both progressed just now; ends failed + rejected, and the member can upload again
test "a run whose import is rejected under it writes nothing more" # reject from inside the finder stub; no list items, outcome :superseded
test "a book created while its import was being rejected is gone after the next sweep"
test "the sweep keeps a rejected import's book that another import uses"
```

- [ ] **Step 2: Run them.** Expected: "This import is still running…" refusal.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** the goodreads_imports and admin controller tests. Expected: PASS.
- [ ] **Step 5: Commit** — `Goodreads import: an admin can reject a running import`

### Task 8: Tell the admin, document, prove it

**Files:** Modify `app/views/admin_mailer/goodreads_import_finished.{html,text}.erb`, `app/views/admin/books/goodreads_imports/index.html.erb` (the "stuck" sentence) and `show.html.erb`, `app/lib/services/books/goodreads_imports/recover_imports.rb` (class comment), `docs/features/goodreads-import.md`, `docs/manifest.yml`, `docs/launch-todo.md`.

- [ ] **Step 1: Write the failing mailer test:** the email has `Unchecked: 2`, and `Lookups stopped: too few of this file's books are on Goodreads` only for a stopped import. Both also show on the admin page.
- [ ] **Step 2: Run it, implement, run again.** `bin/rails test test/mailers/admin_mailer_test.rb`. Expected: FAIL, then PASS.
- [ ] **Step 3: Update the docs.** In `goodreads-import.md`, "Goodreads verification" and "Member import": the outcome table from Task 3, turns in the line, the stop rule, retries, 5-minute runs, the new meaning of stuck, reject at any time. Remove every statement that a book is created unverified when no page comes; say that only older ones exist. Update the manifest summary.
- [ ] **Step 4: Run everything.** `bin/rails test` (0 failures, no new warning lines), `CI=1 bin/rails zeitwerk:check`, `bundle exec standardrb`.
- [ ] **Step 5: Try it on the dev database.** Check with the user before starting a server or Sidekiq (AGENTS.md, port 3000). Snapshot first: `bin/snapshot-dev-db.sh --label pre-import-waiting`. Upload the 484-book export as a user, with Sidekiq running and **cron off**: the dev database is a production restore, and its scheduled sweeps would start paid enrichment work. Where the recovery sweep is needed, run `bin/rails runner 'Books::Goodreads::RecoverImportsJob.new.perform'`. It completes with the same totals as import 1646 (484 rows, none unchecked). Then upload a 30-row made-up export: no new book, the import completes, lookups stopped.
- [ ] **Step 6: Commit** — `Goodreads import: docs and admin email for waiting imports`
