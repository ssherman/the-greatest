# Goodreads Import Experience, Part 2: Save in Small Batches — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Books reach the member's lists within seconds of being settled, and the finished library is identical to what one single save writes today.

**Architecture:** `WriteLibrary` stops meaning "the whole import, once" and becomes "up to N settled books, again and again": for each book it compares what the rows saved earlier asked for with what all the settled rows ask for, and writes the difference. `SaveSettled` loops it from the run, the settle job and the sweep. `FinishLibrary` runs once, at the end, for what needs the whole file: list order and rows with no answer. A frozen copy of today's `WriteLibrary` stays in the tests as the judge.

**Tech Stack:** Rails 8, PostgreSQL, Sidekiq, Minitest + Mocha.

**Spec:** `docs/superpowers/specs/2026-12-15-goodreads-import-experience-design.md`, sections "Saving in batches" and "Testing". The pages and the email are part 3.

**Start after PR #637 has merged.** Both change `SettleEditionsJob`. Rebase this branch on `main` first.

## Global Constraints

- Run Rails commands from `web-app/`. Services live in `app/lib/services/books/goodreads_imports/` and return `Result = Struct.new(:success?, :data, :errors, keyword_init: true)`. Inside `Services::Books` write `::Books::…` for models.
- **The finished library must be identical to what one single save would have written**: list membership, positions, `completed_on`, `created_at`, reviews, and each row's outcome, detail and error.
- **Do not change** the finder, `Agreement`, `CreateBook`, `ResolveEdition`, the public methods of `LibraryRules`, or anything under `goodreads_replay/`, `goodreads_rebuild/`, `goodreads_reimport/`. Their tests pass unmodified.
- Existing `write_library_test.rb` tests stay as they are, except the two about rows with no answer, which move to `finish_library_test.rb` with the same assertions (Task 3).
- **Lock order: import (`FOR NO KEY UPDATE`), then user, then everything else.** `Revert` and `Approve` already use it. Never the reverse. Nothing here locks an edition.
- Values in `config/initializers/goodreads_imports.rb`: `save_after_editions: 25`, `save_after: 10.seconds.to_i`, `save_books: 100` (books per transaction).
- `ActiveRecord::StatementInvalid` and `ConnectionNotEstablished` re-raise everywhere.
- Migration by generator, with the annotaterb output in the same commit, minus lines for columns this branch's `schema.rb` lacks.
- CI has no Redis; Sidekiq is inline in tests. Use `GoodreadsImportHelper` (`stub_fetch_gate`, `stub_resolution_services`).
- Before each commit: `bundle exec standardrb` and the task's tests. Before the PR: full `bin/rails test`.

## Review Focus

1. The member renames or deletes a list the import made while it is still running: later books follow the renamed list, and a deleted one does not come back (Task 2).
2. An admin merges two of the import's books between batches: one item, one review, no second copy (Task 2).
3. An import that was running when this deploys, or an old import run again: its rows were written without `shelf_lists`, and nothing is written twice or re-created (Task 2).
4. A deploy stops the worker between a batch's commit and the rating averages: the averages are right once the import finishes (Task 3).
5. The member adds books to a list, or moves some, while the import runs: their books keep their places (Task 3).

---

### Task 1: The judge

Built before anything changes, so it records today's behaviour.

**Files:**
- Create: `test/support/single_pass_library.rb`, `test/support/goodreads_library_helper.rb`
- Test: `test/lib/services/books/goodreads_imports/library_in_pieces_test.rb`

**Interfaces — Produces:**
- `SinglePassLibrary.call(import:)`: today's `write_library.rb`, copied verbatim and renamed, with a header saying it is frozen on purpose and must never be "kept in step".
- `GoodreadsLibraryHelper`:
  - `build_library(user:, spec:) -> GoodreadsImport` (status `:writing`, a fixed `created_at`, which items with no Date Added take): one row per spec entry `{book:, exclusive_shelf:, shelves:, shelf_positions:, date_read:, date_added:, rating:, review_body:}`, each on its own edition **with no book yet**.
  - `settle_rows(import, row_numbers)`: gives those rows' editions their book (`resolution: :matched`, `resolved_at`).
  - `library_snapshot(user, import) -> Hash`: lists by name with `[book title, position, completed_on, created_at]` in position order; reviews as `[book title, rating, body, created_at]`; rows as `[row_number, outcome, outcome_detail, error]`. No ids and no `updated_at`.
  - `random_library(random:) -> {before:, rows:}`: 4–10 books, 6–25 rows, several rows per book, shelves from read / to-read / currently-reading / abandoned / classics / favorites, dates, positions and ratings often blank, some reviews over `Review::MAX_BODY_LENGTH`, never two spellings of one shelf (today's code leaves a gap in the positions there; Task 2 does not, and has its own test); `before` is items and reviews the member already had.

- [ ] **Step 1: Write the golden test.** One hand-written file, `MIXED`, covering: two editions of one book; `currently-reading` then `read` for one book; a rated row after a text-only row; a later read date in a later row; a custom shelf with positions out of row order; a book the member already had with a blank date; a book the member already reviewed. Assert `library_snapshot` after `WriteLibrary.call` against **literal expected values** written in the test, not computed.
- [ ] **Step 2: Run it.** `bin/rails test test/lib/services/books/goodreads_imports/library_in_pieces_test.rb`. It must pass on today's code; if a literal is wrong, today's code is right.
- [ ] **Step 3: Write the comparison test**, 200 seeds, each library built twice for two new users, one saved by `SinglePassLibrary`, one by `WriteLibrary`:

```ruby
SEEDS.each do |seed|
  library = random_library(random: Random.new(seed))
  assert_equal saved_once(library), saved_by(library) { |import| WriteLibrary.call(import: import) }, "seed #{seed}"
end
```

- [ ] **Step 4: Prove the judge can fail.** Change the review tie-break in `LibraryRules.review_winner` locally, see a seed fail, then put it back. The copy calls `LibraryRules`, so **inline `review_winner`, `completed_on`, `review_attributes` and `build_review` into it** first, or both sides change together.
- [ ] **Step 5: Commit** `Goodreads import: record what one save writes`.

---

### Task 2: WriteLibrary writes the difference

**Files:**
- Create: `db/migrate/*_add_saved_library_state_to_books_goodreads_imports.rb`
- Modify: `write_library.rb`, `app/models/books/goodreads_import.rb` (annotation), `config/initializers/goodreads_imports.rb`
- Test: `write_library_test.rb`, `library_in_pieces_test.rb`

**Interfaces — Produces:**
- `books_goodreads_imports.shelf_lists` (jsonb, default `{}`, not null): custom shelf key → `{"id" => list id, "created" => true|false}`. Part 3 reads `created` for its "New list" mark.
- `books_goodreads_imports.ordered_item_id` (bigint, null): Task 3's.
- `WriteLibrary.call(import:, limit: nil)`: saves up to `limit` books (all when nil), lowest row number first. `data[:books]` = how many it took; 0 means nothing was ready.
- Row `applied` gains `"dated_item_ids"`: items of the member's own whose blank date this import filled. It never counts as "wrote something", and `Revert` ignores it, as today.

**What changes**

- It runs while the import is `in_progress?` and not rejected, not only in `writing`. Both locks are taken in the order above, and the import is re-read under them.
- Pending rows whose edition is parked are marked `parked` on every call. Rows whose edition has no answer yet are left alone unless the import is `writing` (Task 3 moves that part out).
- For each chosen book it loads **all** the import's rows on that book: `saved` (applied or skipped) and `fresh` (pending). `unchecked` rows were given up on and take no part.
- Shelf key: the three default shelves as today; any other shelf is `shelf.tr("-", " ").squish.downcase`, so `sci-fi` and `sci fi` are one want on one list.

| For a list the book's rows ask for | Do |
|---|---|
| Nothing saved earlier asked for it, book not on it | Insert, as today |
| Nothing saved earlier asked for it, book on it | Fill a blank `completed_on`, as today; record the id in `dated_item_ids` |
| Asked for by a saved row, item gone | Nothing: the member removed it |
| Asked for by a saved row, item is ours or dated by us, and its date is still the one the saved rows gave | Set the date all rows give |
| Same, and the date is something else | Nothing: the member changed it |
| Item is ours and an earlier `date_added` arrives | `created_at` becomes that date |

- **Which list.** `shelf_lists` by id first, so a rename is followed. An id whose list is gone means the member deleted it: write nothing for that shelf. No entry: match by name. Create only when no saved row asked for that shelf, so an old import run again does not bring a deleted list back.
- **Reading.** The first time a `read` row arrives for a book, its reading item goes, as today, and if this import wrote it, its id comes out of `applied`. When a saved row was already `read`, the reading list is left alone: the member may have started it again.
- **Review.** Only when the winner among all rows is a fresh row:
  - no review and none written earlier by this import: write it, as today;
  - the review is the one this import wrote, and its rating, body and title are still what its row gives: update it in place (rating, body, `created_at`) and move `review_id` to the winning row; if the new winner is not valid, delete the review and put the error on the winner, as one save would;
  - anything else: leave it. A review the member deleted stays deleted.
  - "review not imported" is cleared from a row that is no longer the winner.
- **Outcome.** Recomputed for every row of the book: `applied` if any row holds a list item id or `review_id`, else `skipped`. `skipped_count` is recounted.

- [ ] **Step 1: Migration.** `bin/rails generate migration AddSavedLibraryStateToBooksGoodreadsImports shelf_lists:jsonb ordered_item_id:bigint`, set default and null, migrate, check the annotation diff.
- [ ] **Step 2: Write the failing tests in `library_in_pieces_test.rb`.** Positions inside a list are compared as membership until Task 3 (`library_snapshot(..., order: false)`):

```ruby
[1, 3].each do |size|
  test "the mixed file saved #{size} rows at a time ends as one save" do
    assert_equal MIXED_EXPECTED_UNORDERED, snapshot_after_pieces(MIXED, size: size, order: false)
  end
end

test "any library saved in any pieces, in any order, ends as one save" do
  SEEDS.each do |seed|
    random = Random.new(seed)
    library = random_library(random: random)
    assert_equal saved_once(library, order: false), saved_in_pieces(library, random: random, order: false), "seed #{seed}"
  end
end
```

`saved_in_pieces` shuffles the row numbers, cuts them at random, and for each piece calls `settle_rows` then `WriteLibrary.call`.

- [ ] **Step 3: Write the failing tests for a member who is there**, in `write_library_test.rb`. Each saves one row, acts as the member, then saves a second row of the same book:
  - removed from the list → not added back
  - date changed → kept; date untouched → the later read date
  - own item with its own date equal to the first row's → unchanged (it was never dated by us)
  - review edited → kept; review deleted → not written again; review untouched → replaced, same id
  - put back on reading after a saved `read` row → stays there when another `read` row arrives
  - list renamed → the next book on that shelf goes to the renamed list, and no second list appears
  - list deleted → the next book on that shelf creates none, and its row is `skipped`
  - the two books merged between saves (`Books::Book::Merger`) → one item and one review
  - rows written earlier with `shelf_lists` empty → no list or item twice
  - one book on both `sci-fi` and `sci fi` → one item, and no gap before the next book
  - `limit: 1` with two ready books → takes the lower row number, `data[:books] == 1`
  - import `resolving`, `verifying` and `queued` → writes; `complete`, `failed`, rejected → writes nothing
- [ ] **Step 4: Run, see them fail, implement, see them pass.** If `write_library.rb` passes about 300 lines, take the review part out into `write_reviews.rb`.
- [ ] **Step 5: Run** `bin/rails test test/lib/services/books test/sidekiq/books`. Expected: no failures.
- [ ] **Step 6: Commit** `Goodreads import: saving a book again writes only what is new`.

---

### Task 3: FinishLibrary

**Files:**
- Create: `app/lib/services/books/goodreads_imports/finish_library.rb`
- Modify: `write_library.rb`, `run_import.rb`
- Test: `finish_library_test.rb`, `library_in_pieces_test.rb`, `write_library_test.rb`

**Interfaces — Produces:** `FinishLibrary.call(import:)`, only while the import is `writing` and not rejected, under both locks. `RunImport` calls `WriteLibrary` then `FinishLibrary`.

- **Rows with no answer.** The `unchecked` branch of `settle_unwritable_rows` moves here unchanged, with its two tests.
- **Shelf order.** For each list holding items this import wrote with ids above `ordered_item_id`: sort those items by (lowest position on that shelf over all the book's saved rows, blank last; then lowest row number), and hand out **the positions those items already hold** in that order, in one `UPDATE`. Then set `ordered_item_id` to the highest id written. Nothing else moves, so books the member added meanwhile keep their places.
- **A list the member rearranged is left alone.** Items are inserted in order, so untouched positions follow ids. With `first` the lowest of our new ids on the list, the list is untouched when every item with a lower id comes before all the others, and the others are in id order. If not, skip that list.
- **Averages.** After the commit, recalculate the summary of every book whose review this import wrote, in book id order. `WriteLibrary` still does it per batch; this repairs a batch that was cut off.

- [ ] **Step 1: Write the failing tests.**
  - Task 2's comparison tests, now with positions: drop `order: false` everywhere, and compare with the full literals of `MIXED`.
  - `finish_library_test.rb`: member's book added between two batches keeps its position; one of our items moved to the top → the list is left as it is; an old item moved below ours → left as it is; an item removed and restored → left as it is; a second call changes nothing; an import run again orders only its new items; a review written by a batch whose recalculation never ran has a right summary afterwards; a rejected import changes nothing.
- [ ] **Step 2: Run, see them fail, implement, see them pass.**
- [ ] **Step 3: Commit** `Goodreads import: the finished lists are in shelf order however they were saved`.

---

### Task 4: The run saves as it goes

**Files:**
- Create: `app/lib/services/books/goodreads_imports/save_settled.rb`
- Modify: `resolve_import.rb`, `run_import.rb`
- Test: `save_settled_test.rb`, `resolve_import_test.rb`, `run_import_test.rb`, `dry_run_test.rb`

**Interfaces — Produces:** `SaveSettled.call(import:)`: calls `WriteLibrary` with `limit: save_books` until `data[:books]` is 0, touching the import after each one (the sweep's heartbeat). `data[:books]` is the total.

- `ResolveImport` saves before its first edition (a returning member's whole file may already be matched), after an edition once 25 have been resolved or 10 seconds have passed since the last save, and once when the loop ends, whether it finished or its slice did.
- `RunImport` calls `SaveSettled` then `FinishLibrary` in `writing`.
- An error while saving is the run's error: it takes the existing retries. Nothing saved earlier is lost.
- `DryRun` writes nothing: its import is `complete`, which `WriteLibrary` refuses.

- [ ] **Step 1: Write the failing tests.**
  - 250 books already matched: on the lists before the first edition is resolved, in 3 transactions
  - 26 unresolved editions with a frozen clock: 25 saved when the 26th starts (a finder stub reads the read list)
  - an 11-second edition: saved before the next one starts
  - a run that hands back after its slice leaves every settled book saved
  - an import that goes to `verifying` has its matched books on the lists while it waits
  - saving raises once: the import is queued for its retry, and the retry completes with the library of a clean run
  - a dry run leaves no list item and no list
- [ ] **Step 2: Run, see them fail, implement, see them pass.** The existing `run_import_test.rb` stubs of `WriteLibrary` move to `SaveSettled` where they stand for "the write".
- [ ] **Step 3: Commit** `Goodreads import: books reach the lists while the import runs`.

---

### Task 5: Books settled later

**Files:**
- Modify: `save_settled.rb`, `app/sidekiq/books/goodreads/settle_editions_job.rb`, `recover_imports.rb`
- Test: `save_settled_test.rb`, `settle_editions_job_test.rb`, `recover_imports_test.rb`

**Interfaces — Produces:** `SaveSettled.for_goodreads_id(id)`: for each member import in progress and not rejected with a pending row on an edition of that id, `call`. One import's error is logged and the rest go on; Postgres errors re-raise.

- `SettleEditionsJob` calls it after its editions and before `RequestLookups.for_goodreads_id`, so a book is on the lists before its import can be resumed and finished.
- The sweep saves each `verifying` member import after `request_lookups` and before `resume_waiting`. This covers a lost save, and an import whose wait another import's match ended.

- [ ] **Step 1: Write the failing tests.** One of two waiting books settles: it is on the list, the other still waits, the import is still `verifying`; two imports waiting on one book both get it; one import failing to save does not stop the other; a page that says "not found" marks the row `parked` and adds nothing; the sweep saves a settled book nobody saved, and does not touch a `resolving` import.
- [ ] **Step 2: Run, see them fail, implement, see them pass.**
- [ ] **Step 3: Commit** `Goodreads import: a book Goodreads confirms later goes on the lists at once`.

---

### Task 6: Reject in the middle, and two saves at once

**Files:**
- Test: `revert_test.rb`; create `save_concurrency_test.rb` (real connections, as `settle_edition_concurrency_test.rb`)
- Modify: only if a test finds a fault

- [ ] **Step 1: Write the tests.**
  - Reject after some batches, with one row still waiting: every item and review the import wrote is gone, the member's own are untouched, positions are 1..N, created books are gone, and a later settle writes nothing.
  - Reject while a batch holds its locks: the reject waits, then removes that batch too. The other way round: the batch writes nothing.
  - The run and a settle job save the same import at once: each book once, no deadlock.
  - The member moves an item while a batch saves: both succeed, positions are 1..N.
  - `SetAside` hands an edition to an import whose batch is saving: no deadlock.
- [ ] **Step 2: Run them 20 times.** `for i in $(seq 20); do bin/rails test test/lib/services/books/goodreads_imports/save_concurrency_test.rb || break; done`. Expected: 20 passes.
- [ ] **Step 3: Commit** `Goodreads import: rejecting an import halfway undoes every batch`.

---

### Task 7: Whole imports, and the docs

**Files:**
- Test: `joke_file_test.rb`, `library_in_pieces_test.rb`
- Modify: `docs/features/goodreads-import.md`, `docs/manifest.yml`, `docs/launch-todo.md`

- [ ] **Step 1: Write the tests.** Through the real `RunImport` and settle jobs: `MIXED` with two of its books waiting for Goodreads and a slice of one edition per run ends as the literal library; uploading the same file again changes nothing and every row is `skipped`; the joke file with three real books first puts those three on the lists, creates nothing, and leaves no list for a shelf only invented books were on.
- [ ] **Step 2: Docs.** Rewrite the "WriteLibrary" part of the feature doc: when books are saved, the table from Task 2, the order rule, the lock order. Note on the launch step that an import running during the deploy carries on.
- [ ] **Step 3: Full suite, `standardrb`, `CI=1 bin/rails zeitwerk:check`.**
- [ ] **Step 4: Commit** `Goodreads import: docs for saving in batches`.
- [ ] **Step 5: Before the PR merges**, run the real 484-book file locally on a restored backup, as for part 1, and compare the library row by row with the part 1 run.

## Calls made while planning

- A list the member **renames** while the import runs keeps receiving its books. One they **delete** does not come back. The spec only covers single books.
- A list is left unsorted if the member rearranged it while the import ran. `manually_ordered`, recorded per list the first time the import writes to it (`list_orders`), decides. A book removed and put back with Undo keeps its place and does not count, so it no longer leaves the list unsorted.
- The date a save writes on an item is recorded per item (`dates` on the row). The import may change a date only while the item still holds the one it wrote.
- The settle job and the recovery sweep re-raise only the database errors another try can cure (a lost connection, a cancelled or timed-out query, a lock wait, a deadlock, a serialization failure). Any other error is logged with the import's id, so one import's data never stops the others.
- Two things happening in the same millisecond (a merge that commits during a save, say) are accepted, as before. No tests or code for them.
- Custom lists a rejected import created stay, empty, as today.
