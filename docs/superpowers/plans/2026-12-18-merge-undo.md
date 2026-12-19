# Merge Undo Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every book and author merge saves a record of what it changed, and an `undo_merge` admin MCP tool reverses a merge from that record, putting back only what nobody has changed since.

**Architecture:** One table, `books_merge_snapshots`, with three jsonb columns (`before`, `after`, `added`). Both mergers capture rows inside their transaction through a shared capture service driven by a declared list of (table, column) scopes. `Services::Books::UndoMerge` does a per-column three-way restore entirely in SQL (`to_jsonb` out, `jsonb_populate_record(set)` back in), so no Ruby type casting is involved. A new admin API endpoint, described in the OpenAPI document, becomes the MCP tool.

**Tech Stack:** Rails 8, PostgreSQL jsonb, Minitest + fixtures + Mocha, Sidekiq + sidekiq-cron, the OpenAPI-driven admin MCP server.

**Spec:** `docs/superpowers/specs/2026-12-18-merge-undo-design.md`

## Global Constraints

- Run Rails commands from `web-app/`; docs live in the repo-root `docs/`.
- Use generators: `bin/rails generate model books/merge_snapshot …` and `bin/rails generate sidekiq:job books/prune_merge_snapshots`.
- `bin/rails db:migrate` runs annotaterb. Never set `ANNOTATERB_SKIP_ON_DB_TASKS`. Drop annotation lines for columns not in this branch's `schema.rb`.
- Services live in `app/lib/services/books/…` and return `Result = Struct.new(:success?, :data, :errors, keyword_init: true)`.
- Never call a merger or `UndoMerge` inside a caller's transaction.
- Minitest 6: `assert_nil`, never `assert_equal nil`. Controller tests assert behaviour (status, params), never copy.
- Undo never overwrites a value that changed after the merge; whatever it holds back, it reports.
- Retention: 90 days. Pair note limit: the same 1,000 characters as the duplicate pair notes.
- Before claiming done: `bin/rails test`, `bundle exec standardrb`, `CI=1 bin/rails zeitwerk:check`. There is no new page, so no Playwright test.
- Never commit to `main`. Work on `worktree-merge-undo`.

## Review Focus

1. **A second merge into the same survivor, then undo of the first** (A→B, C→B, undo A): B keeps everything C brought (filled fields, year, titles, identifier `source` upgrades). Test: Task 5 `chained merges keep the later merge's work`.
2. **A survivor field edited after the merge** (the agent fixes the year with `update_book` and then undoes): the edit stays and the report names the column. Test: Task 5 `an edit after the merge is kept and reported`.
3. **Merge, undo, then merge the same two records again**: the second merge must not fail on the unique index, and undoing it again must work. Test: Task 5 `merge, undo, merge again, undo again`.
4. **Undo called twice, or for a merge whose survivor was itself merged away since**: a clear refusal and no partial writes. Test: Task 5 `refuses an undone snapshot` and `refuses when the survivor is gone`.
5. **An author undo puts book credits back on the books**: the restored author shows on its books' pages and in search. Test: Task 6 `undo reindexes the books whose authorship moved back`.

---

## File Structure

| File | Responsibility |
|---|---|
| `web-app/db/migrate/…_create_books_merge_snapshots.rb` | the table |
| `web-app/app/models/books/merge_snapshot.rb` | associations, `live` scope |
| `web-app/app/lib/services/books/merge_snapshots/scopes.rb` | the declared capture scopes per record type and side |
| `web-app/app/lib/services/books/merge_snapshots/capture.rb` | runs scopes into `{table => [row jsonb]}`; re-reads rows by id |
| `web-app/app/lib/services/books/merge_snapshots/recorder.rb` | the merger-facing object: `start` before writes, `finish` before commit |
| `web-app/app/lib/services/books/undo_merge.rb` | the undo transaction and its report |
| `web-app/app/lib/services/books/undo_merge/follow_ups.rb` | post-commit work per record type |
| `web-app/app/lib/books/book/merger.rb`, `…/author/merger.rb` | call the recorder |
| `web-app/app/controllers/api/v1/admin/books/merge_undos_controller.rb` | the endpoint |
| `web-app/config/api/v1/admin_openapi.yaml` | `undoMerge` operation + schemas |
| `web-app/app/sidekiq/books/prune_merge_snapshots_job.rb` + `config/schedule.yml` | retention |
| `web-app/lib/tasks/books/merge_snapshots.rake` + `app/lib/services/books/merge_snapshots/from_backup.rb` | the one-off for 74265 |

---

### Task 1: The table and model

**Files:**
- Create (generator): `web-app/db/migrate/<ts>_create_books_merge_snapshots.rb`, `web-app/app/models/books/merge_snapshot.rb`, `web-app/test/models/books/merge_snapshot_test.rb`, `web-app/test/fixtures/books/merge_snapshots.yml` (empty)
- Modify: `web-app/db/schema.rb` (by migrate)

**Interfaces:**
- Produces: `Books::MergeSnapshot` with columns `item_type:string not null`, `source_id:bigint not null`, `target_id:bigint not null`, `before:jsonb not null default {}`, `after:jsonb not null default {}`, `added:jsonb not null default {}`, `affected_ranking_configuration_ids:bigint[] not null default []`, `merged_by_id:bigint` (FK users, nullify), `merged_via:integer` (enum `{admin_ui: 0, api: 1}`, prefix `merged_via`, same values as `DuplicateCandidate.resolved_via`), `undone_at:datetime`, `undone_by_id:bigint` (FK users, nullify), `undo_note:text`, `undo_report:jsonb`, timestamps. Indexes: unique `(item_type, source_id) WHERE undone_at IS NULL` named `index_books_merge_snapshots_live_source`; `(item_type, target_id)`; `created_at`. Scope `live` = `where(undone_at: nil)`. `belongs_to :merged_by, :undone_by, class_name: "User", optional: true`, and the matching `has_many … dependent: :nullify` on `User` (standing rule: a user FK needs the has_many).

- [ ] **Step 1: Write the failing tests** in `merge_snapshot_test.rb`: `live excludes undone snapshots`; `two live snapshots for one source id are refused` (second `create!` raises `ActiveRecord::RecordNotUnique`); `an undone snapshot does not block a new live one for the same source id`.
- [ ] **Step 2: Run** `bin/rails test test/models/books/merge_snapshot_test.rb`. Expected: FAIL (no table).
- [ ] **Step 3: Generate the model, edit the migration** to the columns and indexes above, add the `has_many` lines on `User`, run `bin/rails db:migrate` (annotaterb runs).
- [ ] **Step 4: Run** the model test. Expected: PASS.
- [ ] **Step 5: Commit** `Books::MergeSnapshot: the record a merge leaves for undo`.

### Task 2: Capture scopes, capture service, coverage test

**Files:**
- Create: `web-app/app/lib/services/books/merge_snapshots/scopes.rb`, `…/capture.rb`
- Test: `web-app/test/lib/services/books/merge_snapshots/scopes_test.rb`, `…/capture_test.rb`

**Interfaces:**
- Produces:
  - `Services::Books::MergeSnapshots::Scopes::Entry = Data.define(:table, :column, :type_column, :sql)`. `sql` is nil for a plain entry (`column = :id [AND type_column = :type]`) or a SQL condition on alias `t` using `:id` and `:type` binds (for subqueries such as `correction_fields` via `corrections`, `record_redirects` via `from_id`/`to_id`, `duplicate_candidates` via `item_a_id`/`item_b_id`).
  - `Scopes.source(item_type) -> Array<Entry>` and `Scopes.survivor(item_type) -> Array<Entry>`, ordered parents first (the record's own table first, then children, then grandchildren). Insert order in undo follows this order; deletes run in reverse.
  - `Scopes::EXCLUDED = {"Books::Book" => {[table, column] => "reason"}, "Books::Author" => {…}}`
  - `Capture.rows(entries, id:, type:) -> Hash{String => Array<Hash>}` (table → rows as parsed `to_jsonb` hashes, ordered by `id`; tables with no rows are omitted).
  - `Capture.by_ids(Hash{String => Array<Integer>}) -> Hash{String => Array<Hash>}`.

**What the source lists must cover** (from the spec's Constraints, checked against `reflect_on_all_associations` and `db/schema.rb`): every non-through, unscoped `has_many`/`has_one` of the model; for books also `correction_fields` (via `corrections`), `books_verification_findings.other_book_id`, `books_rebuild_book_surveys.book_id`, `books_verifications.pair_book_id`, `books_book_submissions.list_item_id`/`user_list_item_id` for the source's list items and reader entries, `match_decisions` whose `subject` is one of the source's list items; for both types `books_series.representative_book_id` (books), `record_redirects` (`item_type = :type AND (from_id IN (:id) OR to_id = :id)`), `duplicate_candidates` naming the id, and `match_decisions` with `record` or `subject` = the record. **Survivor lists:** the record's own row plus every table the merger writes on the target's side. Read each merger's `merge_*` methods for it; for books at least `identifiers`, `list_items`, `category_items`, `books_book_countries`, `books_identifier_rejections`, `books_book_submissions`, `alternate_titles` (`alternate_title_records`), `cleared_fields`, `human_set_fields`, `buy_links`, `descriptions` (rank changes), `record_redirects` (`from_id = target`), `books_series` (`representative_book_id = target`). Do the equivalent for authors from `app/lib/books/author/merger.rb`.

**Capture SQL** (the decision the implementer cannot infer): `SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.id), '[]'::jsonb) FROM <table> t WHERE <condition>`, binds via `sanitize_sql_array`. Postgres does the serialisation, and Task 5 restores with `jsonb_populate_record(set)`, so every column type round-trips.

- [ ] **Step 1: Write the failing tests.**
  - `scopes_test.rb`, `every association of Books::Book is captured or excluded with a reason`: for each `reflect_on_all_associations` reflection, excluding `belongs_to`, `through:` and scoped ones (`primary_image`, `primary_ranked_item`), assert `[klass.table_name, foreign_key]` is in `Scopes.source("Books::Book").map { [_1.table, _1.column] }` or a key of `EXCLUDED["Books::Book"]`. The same test for `Books::Author`.
  - `every foreign key to books_books is captured or excluded`: iterate `ActiveRecord::Base.connection.tables.flat_map { connection.foreign_keys(_1) }` where `to_table` is `books_books` (and `books_authors` for authors), excluding `books_books`' own FKs, and assert as above.
  - `capture_test.rb`: `rows returns the record's rows keyed by table`; `rows omits empty tables`; `a jsonb and an array column round-trip unchanged` (capture a `books_books` row with `alternate_titles` and a `duplicate_candidates` row with `evidence`, assert the hash values equal the model attributes as JSON); `by_ids returns only the named rows`.
- [ ] **Step 2: Run** both test files. Expected: FAIL (constants missing).
- [ ] **Step 3: Implement** `Scopes` and `Capture`.
- [ ] **Step 4: Run** both test files. Expected: PASS.
- [ ] **Step 5: Commit** `Merge snapshots: what a merge captures, and a test that nothing is missed`.

### Task 3: The book merger writes its snapshot

**Files:**
- Create: `web-app/app/lib/services/books/merge_snapshots/recorder.rb`
- Modify: `web-app/app/lib/books/book/merger.rb` (`#call`)
- Test: `web-app/test/lib/services/books/merge_snapshots/recorder_test.rb`, `web-app/test/lib/books/book/merger_test.rb`

**Interfaces:**
- Consumes: `Scopes.source/survivor`, `Capture.rows/by_ids` (Task 2).
- Produces: `Services::Books::MergeSnapshots::Recorder.new(item_type:, source_id:, target_id:)` with `#start` (captures `before` = source scopes for `source_id` merged with survivor scopes for `target_id`, keyed by table, rows de-duplicated by `id`) and `#finish(affected_ranking_configuration_ids:) -> Books::MergeSnapshot` (captures `after` = `Capture.by_ids` of every id in `before` that still exists, plus survivor scopes for `target_id`; `added` = ids in `after` not in `before`, per table; creates the row with `merged_by_id: Current.acting_user&.id`, `merged_via: Current.acting_via`). Merger exposes `attr_reader :snapshot`.

In `Books::Book::Merger#call`: `recorder.start` right after the precondition check and before `collect_affected_ranking_configurations`; `@snapshot = recorder.finish(…)` right after `destroy_source_book`, still inside the transaction. Any existing live snapshot for this source id cannot exist (the source row exists), so no extra guard.

- [ ] **Step 1: Write the failing tests** in `merger_test.rb`:
  - `a merge records a snapshot`: after `Merger.call`, one live `Books::MergeSnapshot` with `item_type: "Books::Book"`, `source_id`/`target_id`, `before["books_books"]` holding both books' rows, `after["books_books"]` holding only the target's.
  - `a copied category item is listed as added`: the source has a direct category the target lacks; `added["category_items"]` holds the new row's id.
  - `a failed precondition leaves no snapshot` (precondition returning a String).
  - `a merge that raises before commit leaves no snapshot` (stub `merge_reviews` to raise).
  - In `test/lib/services/books/admin_merge_test.rb`: `a dry run leaves no snapshot`.
- [ ] **Step 2: Run** `bin/rails test test/lib/books/book/merger_test.rb test/lib/services/books/admin_merge_test.rb`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement** `Recorder` and the two calls in the merger.
- [ ] **Step 4: Run** the merger, admin merge, Goodreads replay apply and book submission merge tests (`test/lib/books/book/ test/lib/services/books/admin_merge_test.rb test/lib/services/books/goodreads_replay/ test/lib/services/books/book_submissions/`). Expected: PASS.
- [ ] **Step 5: Commit** `Book merger: save a snapshot inside the merge`.

### Task 4: The author merger writes its snapshot and collects ranking configurations

**Files:**
- Modify: `web-app/app/lib/books/author/merger.rb`
- Test: `web-app/test/lib/books/author/merger_test.rb`

**Interfaces:**
- Consumes: `Recorder` (Task 3).
- Produces: `Books::Author::Merger#affected_ranking_configurations` (ids from `RankedItem` rows of item_type `Books::Author` for both authors, collected before any write, as the book merger does), `#snapshot`.

- [ ] **Step 1: Write the failing tests:** `a merge records a snapshot` (as Task 3, for authors, asserting `before["books_book_authors"]` holds the source's credits); `affected ranking configurations include both authors' configurations`.
- [ ] **Step 2: Run** `bin/rails test test/lib/books/author/merger_test.rb`. Expected: new tests FAIL.
- [ ] **Step 3: Implement**, recorder placement as in Task 3.
- [ ] **Step 4: Run** `bin/rails test test/lib/books/author/ test/lib/services/books/authors/ test/lib/services/books/goodreads_replay/`. Expected: PASS.
- [ ] **Step 5: Commit** `Author merger: save a snapshot and collect its ranking configurations`.

### Task 5: Undo for books

**Files:**
- Create: `web-app/app/lib/services/books/undo_merge.rb`, `web-app/app/lib/services/books/undo_merge/follow_ups.rb`
- Test: `web-app/test/lib/services/books/undo_merge_test.rb`

**Interfaces:**
- Consumes: `Books::MergeSnapshot`, `Scopes` (insert/delete order), `Capture.by_ids`.
- Produces: `Services::Books::UndoMerge.call(item_type:, source_id:, note:, dry_run: false) -> Result`. Success `data`: `{restored: <record>, survivor: <record>, report: Hash}` (`restored` is nil on a dry run). Failure `data: {reason: :not_found | :survivor_gone | :source_taken}` with a message in `errors`. Report shape:
  `{"moved_back" => {table => count}, "reinserted" => {table => count}, "deleted" => {table => count}, "held_back" => [{"table", "id", "column" (nil for a whole row), "reason" ("changed_since" | "unique_clash" | "gone"), "current", "would_restore"}]}`.

**Algorithm** (one transaction; lock the survivor row first). For each table in `before ∪ after`, in Scopes order, and each row id, with B = `before` row, A = `after` row, C = the current row (`Capture.by_ids`):

| B | A | C | action |
|---|---|---|---|
| yes | no | no | insert B (`INSERT INTO t SELECT * FROM jsonb_populate_recordset(NULL::t, :rows)`); a unique violation → savepoint rollback, held back `unique_clash` |
| yes | no | yes | held back `unique_clash` (something took its id) |
| yes | yes | yes | for each column present in both B and A where B ≠ A (a partial row, as Task 10 builds, is valid input): if C = A, set it to B; else held back `changed_since` (`UPDATE t SET col = r.col FROM jsonb_populate_record(NULL::t, :row) r WHERE t.id = r.id`) |
| yes | yes | no | held back `gone` |
| no | yes | yes | delete if C = A on every column, else held back `changed_since` |
| no | yes | no | nothing |

The source's own `books_books` row is the B-only case and goes first. **Array exception:** for `books_books.alternate_titles` and `books_authors.alternate_names`, when C ≠ A, set the column to C minus (A − B), keeping C's order, instead of holding it back. `updated_at` follows: a row the undo writes gets `updated_at = now()`, and `updated_at`/`created_at` are never compared or held back.

Before the table walk: refuse with `:not_found` when no live snapshot for (`item_type`, `source_id`); `:survivor_gone` when the target row is missing; `:source_taken` when a row with `source_id` exists. After the walk, in the same transaction: delete `record_redirects` rows with `item_type` and `from_id = source_id`; set the pair `(min, max)` on `duplicate_candidates` to `not_duplicate`, `resolved_at` now, `resolved_by_id: Current.acting_user&.id`, `resolved_via: Current.acting_via`, `resolution_note: note`, lease cleared; if no pair row exists create one with `source: :human`, so the duplicate checks do not raise it again; set `undone_at`, `undone_by_id`, `undo_note`, `undo_report`. **Dry run:** the whole transaction then `raise ActiveRecord::Rollback`, returning the report; no follow-ups.

**Follow-ups** (`UndoMerge::FollowUps.call(snapshot:)`, after commit, each rescued and logged like the merger's `run_post_commit_steps`): `SearchIndexRequest` `index_item` for both records (unless `Services::BooksMigration.search_indexing_suppressed?`); `Categories::AncestorReconciler.call(item_ids: [source, target])`; `Services::Reviews::SummaryRecalculator.recalculate` for both; `Books::Country.reset_counters(id, :book_countries)` for each country id in the snapshot's `books_book_countries` rows; `Category.reset_counters(id, :category_items)` for each category id in the snapshot's `category_items` rows; `Services::Books::BuyLinks::Sync` for both books; `RequestRefresh.call_for_ids(snapshot.affected_ranking_configuration_ids, delay: 5.minutes)`; `GenerateUserFavoritesListsJob.perform_async("Books::UserList")`.

- [ ] **Step 1: Write the failing tests** (stub the jobs the merger tests stub):
  - `round trip restores both books`: give the source rows in every source table the fixtures make practical (edition, identifier, a colliding identifier, list item, colliding list item, reader entry, colliding reader entry, review, description, category item, country, series link, relationship, image, correction with a field, cleared field, ranked item), dump both books with a helper `dump(book_ids)` that runs `Capture.rows` for both sides of both ids, merge, undo, dump again, `assert_equal before_dump, after_dump` ignoring `updated_at`.
  - `undo deletes the redirects and dismisses the pair`: the pair is `not_duplicate` with the note; no `RecordRedirect` for the source id.
  - `undo of a merge outside the queue records a not_duplicate pair`.
  - `chained merges keep the later merge's work` (Review Focus 1): A→B, C→B, undo A. B keeps C's `alternate_titles` entry, C's earlier year, and C's identifier rows; the report's `held_back` lists any column C's merge also changed.
  - `an edit after the merge is kept and reported` (Review Focus 2): after the merge, set the target's `first_published_year`; after undo it keeps the new value and `held_back` contains `{"table" => "books_books", "column" => "first_published_year", "reason" => "changed_since"}`.
  - `a row moved by the merge and edited since moves back with the edit` (change a reader entry's `completed_on`).
  - `a reader entry added to the survivor after the merge stays on the survivor`.
  - `merge, undo, merge again, undo again` (Review Focus 3).
  - `refuses an undone snapshot` and `refuses when the survivor is gone` (Review Focus 4): `success?` false, the right `reason`, nothing written (count `books_books`).
  - `refuses when the source id is taken`.
  - `a dry run returns the report and changes nothing`, and `the dry run's report equals the real run's`.
  - `follow-ups recount country and category counters` (assert `book_count`/`item_count` after undo match a fresh count).
- [ ] **Step 2: Run** `bin/rails test test/lib/services/books/undo_merge_test.rb`. Expected: FAIL (service missing).
- [ ] **Step 3: Implement** `UndoMerge` and `FollowUps`.
- [ ] **Step 4: Run** the test file. Expected: PASS. If the round trip shows a table that differs, the survivor scope list (Task 2) is missing a table the merger writes: add it there, not a special case here.
- [ ] **Step 5: Commit** `UndoMerge: put back what a book merge changed and nobody touched since`.

### Task 6: Undo for authors

**Files:**
- Modify: `web-app/app/lib/services/books/undo_merge/follow_ups.rb`
- Test: `web-app/test/lib/services/books/undo_merge_author_test.rb`

**Interfaces:**
- Consumes: `UndoMerge.call(item_type: "Books::Author", …)` (Task 5). The table walk is generic; only follow-ups differ.
- Produces: author follow-ups: reindex both authors, reindex every book id in the snapshot's `books_book_authors` rows (books embed `author_names`), `Categories::AncestorReconciler`, counter resets for `books_author_countries` countries and categories, ranking refresh for the snapshot's configuration ids.

- [ ] **Step 1: Write the failing tests:** `round trip restores both authors` (credits, a colliding credit on a shared book, identifiers, a relationship, a country, an alternate name, a category); `chained author merges keep the later merge's alternate names`; `undo reindexes the books whose authorship moved back` (Review Focus 5: assert a `SearchIndexRequest` for each such book).
- [ ] **Step 2: Run** the new file. Expected: FAIL on follow-ups (and on any author survivor table Task 2 missed).
- [ ] **Step 3: Implement** the author follow-ups; fix any missing survivor scope in `Scopes`.
- [ ] **Step 4: Run** `bin/rails test test/lib/services/books/`. Expected: PASS.
- [ ] **Step 5: Commit** `UndoMerge: authors`.

### Task 7: The `undo_merge` endpoint and MCP tool

**Files:**
- Create: `web-app/app/controllers/api/v1/admin/books/merge_undos_controller.rb`
- Modify: `web-app/config/routes.rb` (next to `books/:id/merge`: `post "merge_undos", to: "merge_undos#create"`), `web-app/config/api/v1/admin_openapi.yaml`, `web-app/test/lib/mcp/admin_catalog_test.rb`, `web-app/test/lib/mcp/tool_directory_test.rb`
- Test: `web-app/test/controllers/api/v1/admin/books/merge_undos_controller_test.rb`

**Interfaces:**
- Consumes: `UndoMerge.call`.
- Produces: `POST /api/v1/admin/books/merge_undos`, scope `books:admin:merge`, body `{item_type: "book"|"author", id: <deleted id>, note: <1..1000 chars>, dry_run: bool (default false)}`. Authorize `destroy?` on the survivor (the snapshot's target) with `Books::BookPolicy`/`Books::AuthorPolicy`. 200 → `{data: {restored: <resource or null>, survivor: <resource>, report: {...}}, meta: {dry_run:}}`, using `book_merge_resource`/`author_merge_resource` from `MergeFlow`. 400 invalid params; 403 policy; 404 `:not_found`; 422 `:survivor_gone`/`:source_taken`. Log `event=api_admin_merge_undo` like `log_merge`. OpenAPI: `operationId: undoMerge` (tool `undo_merge`), `x-domain: books`, `x-mcp.destructive: true`, a response schema `AdminMergeUndo`. The `x-mcp.description`: reverses a book or author merge by the deleted record's id; puts back only what nobody changed since and lists the rest under `report.held_back`; dry-run first; the pair is then dismissed with the note; use it at once when you find you merged a pair you should not have.

- [ ] **Step 1: Write the failing tests:** controller: `undoes a book merge` (200, the source exists again), `dry run changes nothing` (200, source still missing), `404 for a merge with no snapshot`, `422 when the survivor is gone`, `400 without a note`, `400 for an unknown item_type`, `403 for a token without books:admin:merge`. Catalog tests: add `undoMerge` to `DESTRUCTIVE` and `undo_merge` to the expected names; bump the counts by one (113 → 114, "twenty-two destructive" → "twenty-three").
- [ ] **Step 2: Run** the controller and `test/lib/mcp/` tests. Expected: FAIL.
- [ ] **Step 3: Implement** the controller (same `StrictIds` and `render_problem` patterns as `Mergeable`), the route and the OpenAPI entry.
- [ ] **Step 4: Run** `bin/rails test test/controllers/api/v1/admin/books/ test/lib/mcp/ test/lint/`. Expected: PASS.
- [ ] **Step 5: Commit** `Admin API: undo_merge`.

### Task 8: Prompt, instructions and docs

**Files:**
- Modify: `web-app/config/mcp/books/prompts/duplicates.md.erb` (line 14 and the "do not move them back" line 16 stays), `web-app/config/mcp/books/admin_instructions.md`, `web-app/config/mcp/books/admin_usage.md` (lines 11, 19, 25), `web-app/config/mcp/books/prompts/book_submissions.md.erb` (line 21: "A wrong merge … cannot be undone" → a wrong merge can be undone with `undo_merge`; a wrong reject cannot), the `x-mcp` descriptions of `mergeBook`, `mergeAuthor`, `mergeDuplicateCandidate`, `mergeBookSubmission` in `admin_openapi.yaml` ("with no undelete" → "undo only with undo_merge"), `docs/features/record-merge.md` (an "Undo (books)" section: the snapshot, the three-way rule, the tool, retention), `docs/features/mcp-server.md` (tool list and prompt summary), `docs/manifest.yml` (record-merge summary mentions undo).
- Test: existing prompt/instructions tests under `web-app/test/lib/mcp/` and `web-app/test/lint/docs_manifest_test.rb`.

Duplicates prompt replacement for "A wrong merge deletes a record and cannot be undone; a wrong dismissal only leaves two records that can still be merged later.": "If you find you merged a pair you should not have, undo it at once with undo_merge (the deleted record's id and a note saying why; dry-run first), read its report, and list the undo and anything it held back in your final report. Undo is the safety net, not a reason to merge on a guess: a dismissal still costs nothing, because two records can be merged later." Instructions: "Merges and deletes are permanent" → "Deletes are permanent, and a merge can be reversed only with undo_merge".

- [ ] **Step 1: Run** `grep -rn "cannot be undone\|no undelete\|permanent" web-app/config/mcp web-app/config/api/v1/admin_openapi.yaml` and list every sentence that says a merge is permanent.
- [ ] **Step 2: Edit** each one as above; leave sentences about deletes, rejects and identifier removals alone.
- [ ] **Step 3: Run** `bin/rails test test/lib/mcp/ test/lint/`. Expected: PASS (update any test that pins old wording only if it pins the merge sentence).
- [ ] **Step 4: Commit** `Prompts and docs: a wrong merge can be undone`.

### Task 9: Retention

**Files:**
- Create (generator): `web-app/app/sidekiq/books/prune_merge_snapshots_job.rb`, `web-app/test/sidekiq/books/prune_merge_snapshots_job_test.rb`
- Modify: `web-app/config/schedule.yml`

**Interfaces:**
- Produces: `Books::PruneMergeSnapshotsJob#perform` deletes `Books::MergeSnapshot.where(created_at: ...90.days.ago)` with `in_batches.delete_all`. Schedule entry `books_prune_merge_snapshots`, `cron: "30 4 * * *"`.

- [ ] **Step 1: Write the failing test:** `deletes snapshots older than 90 days and keeps newer ones` (one at 91 days, one at 89).
- [ ] **Step 2: Run** it. Expected: FAIL.
- [ ] **Step 3: Implement** the job and schedule entry.
- [ ] **Step 4: Run** it and `test/config/` schedule tests if any. Expected: PASS.
- [ ] **Step 5: Commit** `Prune merge snapshots after 90 days`.

### Task 10: The one-off record for book 74265

**Files:**
- Create: `web-app/app/lib/services/books/merge_snapshots/from_backup.rb`, `web-app/lib/tasks/books/merge_snapshots.rake`
- Test: `web-app/test/lib/services/books/merge_snapshots/from_backup_test.rb`

**Interfaces:**
- Consumes: `Scopes`, `Capture`, `UndoMerge`, `Books::MergeSnapshot`.
- Produces:
  - `rake books:merge_snapshots:capture[item_type,source_id,target_id,out_path]`: writes `{"source" => Capture.rows(Scopes.source(type), id: source_id), "survivor" => Capture.rows(Scopes.survivor(type), id: target_id)}` as JSON. Run locally with `DATABASE_URL` pointing at the restored backup.
  - `FromBackup.call(backup:, item_type:, source_id:, target_id:, merged_at:) -> Result`, `data: {before:, after:, added:}`, computed against the current database. Rules:
    - **Source rows:** `before` = `backup["source"]`. For each such row that exists now, `after` = that row with only the entry's referencing column(s) set to their current values (moved or nulled rows). Rows gone now stay out of `after` (the merge or the cascade deleted them).
    - **Survivor row:** `before` and `after` hold only the columns the merger fills (`BLANK_FILLABLE`, `first_published_year`, `provisional` for books; the author merger's equivalents), and only where backup ≠ current: `before` = backup, `after` = current. `alternate_titles`/`alternate_names`: `after` = current, `before` = current minus the source's backup title and alternate titles.
    - **Other survivor-side rows:** rows on the target now with `created_at` within ±2 minutes of `merged_at` go to `added` (and `after`); rows in `backup["survivor"]` whose current `updated_at` is in that window go into `before` (backup row) and `after` (current row). Nothing else on the survivor is touched.
  - `rake books:merge_snapshots:load_from_backup[item_type,source_id,target_id,merged_at,backup_path]`: runs `FromBackup` and creates the live snapshot with `merged_via: :api`.

- [ ] **Step 1: Write the failing test** `a snapshot built from a backup undoes a pre-snapshot merge`: capture the `capture` hash for two books, merge them, delete the snapshot the merge wrote (standing in for a merge made before snapshots existed), add an identifier to the survivor, then `FromBackup` + create + `UndoMerge`. Assert the source is back with its editions and list items, the survivor's absorbed alternate title is gone, and the later identifier stays on the survivor.
- [ ] **Step 2: Run** it. Expected: FAIL.
- [ ] **Step 3: Implement** `FromBackup` and the two rake tasks.
- [ ] **Step 4: Run** `bin/rails test test/lib/services/books/`. Expected: PASS.
- [ ] **Step 5: Commit** `Merge snapshots: build one from a backup, for merges made before snapshots`.

**Runbook (after merge and deploy, with Shane's go-ahead; it writes to production):**
1. Download `postgres_the_greatest_backup_20261218T120406Z.sql.gz` and restore it into a new database `the_greatest_backup_20261218` in the local `db` container (`createdb` + `pg_restore` as `bin/refresh-dev-db.sh` does; never touch `the_greatest_development`).
2. Locally: `DATABASE_URL=…/the_greatest_backup_20261218 bin/rails "books:merge_snapshots:capture[Books::Book,74265,2406,tmp/74265-backup.json]"`.
3. Copy the file into the production web container and run `bin/rails "books:merge_snapshots:load_from_backup[Books::Book,74265,2406,2026-12-19T00:43:08Z,/tmp/74265-backup.json]"`.
4. Read what it printed, per table: the ids that will be deleted, the `column: old -> new` changes it will make, and the ids of source rows it will reinsert. Compare the reinserted source rows against production (are they the rows the merge removed?) before the dry run. Then `undo_merge` dry run for book 74265; read the report with Shane; then the real run.
5. Check 2406's alternate titles, page range and year, and 74265's three lists, editions and readers. Drop the local backup database.

### Task 11: Whole-branch verification

- [ ] **Step 1:** `cd web-app && bin/rails test` — expected: 0 failures, 0 errors, no new warning lines.
- [ ] **Step 2:** `bundle exec standardrb` — expected: no offenses.
- [ ] **Step 3:** `CI=1 bin/rails zeitwerk:check` — expected: "All is good!".
- [ ] **Step 4:** `bin/rails db:migrate:status` shows the migration up; the annotation diff only has this branch's columns.
