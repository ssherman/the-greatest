# Undo for book and author merges

Date: 2026-12-18. Status: draft for Shane's approval.

## Why

On 2026-12-19 at 00:43 UTC, Codex, working the duplicate queue through the admin MCP, merged pair 11808
while it was still checking it: book 74265 (*City of My Dreams*, volume 1 of Per Anders Fogelström's
Stockholm series) went into book 2406 (*Stockholm series*). The two share first-volume ISBNs, but the
Swedish list ranks the series, so the volume should have stayed its own book. Codex noticed at once and
said so, but `Books::Book::Merger` destroys the source and nothing records what it moved. The only way
back is a production backup.

Agents decide queue items themselves, and that is the policy (agents decide; a revert is the safety
net, never a hold for a person). The duplicate queue is the one place where an agent's mistake cannot be
reverted. Undo closes that gap, and the agent that made the mistake can use it, since the site has not
launched and nobody else is affected.

## Goals

- Every book merge and every author merge saves a record of what it changes.
- An admin MCP tool, `undo_merge`, reverses a merge from that record: the deleted book or author comes
  back under its old id with the rows it owned, and the survivor gets back what the merge changed.
- Undo never overwrites a change made after the merge, by a later merge, an edit or an import. What it
  leaves alone for that reason, it reports.
- Book 74265 is restored with the same code, from a record built out of the 2026-12-18 backup.
- The duplicates prompt and the MCP server's instructions say that a wrong merge can now be undone,
  and when to do it.

## Non-goals

- An admin web UI button. The MCP tool is what Shane asked for; a button can come later on the same
  service.
- Undo for music, games, category, series or country merges, or for deletes.
- General history of edits (no PaperTrail, no triggers).
- Undoing a merge whose survivor has since been merged away or deleted (refused, see below).

## Anti-goals

- Shadow copies of 25 kinds of data: no hidden "merged" books, no per-table archive tables, no soft
  delete. One table, JSON columns.
- A second-opinion layer or a hold for a person. The agent undoes its own mistake.
- An undo that silently half-works or silently loses later work. Whatever it could not put back, or
  chose not to, it says.

## Constraints

- `Books::Book::Merger` and `Books::Author::Merger` are the only merge paths. Their callers are
  `Services::Books::AdminMerge` (admin UI and the admin API, including `merge_duplicate_candidate`),
  `Actions::Admin::Books::MergeBook`/`MergeAuthor`, the Goodreads replay's `MergeBooks`/`MergeAuthors`,
  `Authors::MergeUnknown` and book submissions' merge. Capturing inside the mergers covers all of
  them.
- The merger moves most rows with `update_all`/`update!`, keeping their ids. Some rows it deletes
  (collisions on identifiers, list items, reader shelf entries, reviews, descriptions, relationships,
  series links, countries, buy links), some it copies (category items are created anew on the
  survivor), and some rows on the *survivor* it changes (an identifier's `source`, a list item's
  `verified`, a category item's `source`, the survivor's placeholder countries are destroyed,
  identifier rejection notes are joined, submissions are closed, alternate titles and blank fields
  filled, `first_published_year` lowered, `provisional` cleared).
- `destroy!` on the source then removes whatever is left, by three routes: `dependent:` associations
  (`ranked_items`, `verification`, `verification_findings`, `alternate_title_records`,
  `edition_candidates`, `cleared_fields`, `human_set_fields`, corrections and their
  `correction_fields`, …); database foreign keys with no association on the model
  (`books_verification_findings.other_book_id` and `books_rebuild_book_surveys.book_id` cascade,
  `books_verifications.pair_book_id` nullifies, and a deleted list item or reader entry nullifies
  `books_book_submissions.list_item_id`/`user_list_item_id` and `match_decisions` subjects); and its
  `after_destroy`, which writes a "deleted" redirect after the merger's own "merged" one.
  `RecordMerge` marks the pair merged, re-keys other pending pairs naming the source and repoints
  `match_decisions`.
- Restored rows are written with bulk inserts and updates, which skip callbacks and counter caches
  (`books_countries.book_count`, `categories.item_count`; reviews keep a summary; category items have
  inherited ancestors). Undo runs those follow-ups explicitly, as the merger does.
- New associations on `Books::Book` must be handled by the merger (standing rule). The same must hold
  for undo, and a test enforces it.
- Merge and undo must not be called inside a caller's transaction (same reason as the merger's
  comment on `#call`).

## Approaches

Shane picked **A**.

- **A. A record saved inside the merge.** The merger writes one row holding the plain column values of
  the rows it touches, as JSON grouped by table. Undo replays it. Covers exactly the thing that cannot
  be undone today, at the cost of one extra step per merge.
- **B. History of every change to every books table** (a gem or database triggers). Undoes anything,
  but adds a write to every change across the site, a history table that grows without limit, and
  undoing a merge would still need the same table-by-table logic as A. Rejected as much more machinery
  for the same result.
- **C. Keep merged records, marked merged and hidden.** The hidden objects Shane ruled out; every query
  in the app would have to filter them. Rejected.

How undo treats a survivor that changed after the merge, Shane picked **put back only what the merge
changed and nobody has touched since** over "undo the newest merge first" (refuse an undo while a later
merge into the same survivor stands; simpler, but no help with ordinary edits) and "restore the captured
state whole" (loses a later merge's work and any edit, silently).

## Design

### The record

One table, `books_merge_snapshots` (model `Books::MergeSnapshot`, via the generator):

| column | |
|---|---|
| `item_type` | `"Books::Book"` or `"Books::Author"` |
| `source_id`, `target_id` | the deleted and surviving ids. Unique index on (`item_type`, `source_id`) **where `undone_at IS NULL`**: an id can only be deleted once at a time, but an undone record can be merged again |
| `before` | jsonb `{table_name => [row attributes, …]}`: every captured row as it was, taken after `lock_books`/`lock_authors` and the precondition, before any write |
| `after` | jsonb, same shape: the survivor's row and every captured survivor-side row as the merge left them, taken just before the transaction ends |
| `added` | jsonb `{table_name => [ids]}`: rows the merge created (copied category items, alternate title records, anything else inserted), taken at the same point as `after` |
| `affected_ranking_configuration_ids` | the book merger already collects these; the author merger starts collecting them the same way |
| `merged_by_id`, `merged_via` | from `Current`, as `RecordMerge` does |
| `undone_at`, `undone_by_id`, `undo_note`, `undo_report` (jsonb) | set by undo |
| timestamps | |

Written inside the merge transaction, so a rolled-back merge leaves no record and a committed merge
always has one. A dry-run merge writes nothing.

**What is captured.**
- The source record's own row, and every row the source's `destroy!` would delete or null: through its
  `has_many`/`has_one` associations (through-associations and scoped duplicates such as
  `primary_image` and `primary_ranked_item` excluded), through the children those cascade to
  (corrections → correction fields), and through the database foreign keys listed under Constraints.
  Plus the inbound rows the merger reaches without an association: `books_series.representative_book_id`,
  redirects, `duplicate_candidates` naming the source, `match_decisions` naming it.
- The survivor's own row, and its rows in the tables the merger writes on the survivor's side (the
  list in Constraints). Not the survivor's other rows: the merger never touches them, and a popular
  survivor's reader rows would make every record large.
- Derived rows (`ranked_items`, verification, findings, edition candidates, rebuild surveys) are
  captured and restored like the rest (Claude's call: one rule for every row is simpler than a list of
  exceptions, and the ranking refresh after undo corrects `ranked_items` anyway).
- Editions move with their own identifiers and images untouched, so an edition's children need no
  capture beyond the edition row.

**Coverage test.** A test reflects on `Books::Book` and `Books::Author` associations **and** on the
schema's foreign keys to `books_books` and `books_authors`, and fails when one is neither captured nor
listed as excluded with a reason. Adding an association or a foreign key then forces a decision about
undo, the way an association already must be handled in the merger.

### Undo

`Services::Books::UndoMerge.call(item_type:, source_id:, note:, dry_run: false)`, one transaction. The
rule throughout: **put back what the merge did, only where nothing has changed it since**, and report
every place that rule held something back.

1. Find the live (not undone) snapshot. Refuse if there is none, if the survivor no longer exists
   (merged away or deleted since), or if a record with the source id exists.
2. Lock the survivor.
3. Insert the source row under its old id from `before`.
4. **Rows the merge moved** (in `before` under the source, still present, still pointing at the
   survivor): move them back by resetting only the foreign key. Any other change made to them since
   stays. A moved row that now points somewhere else (moved again by a later merge) is left and
   reported.
5. **Rows the merge or the cascade deleted** (in `before`, gone now): insert them from `before`. An insert
   that hits a unique index (something new took its place) is skipped and reported. A reader's shelf
   entry keeps its old position: `user_list_items.position` is not unique, so nothing clashes.
6. **Survivor rows the merge changed** (in both `before` and `after`): for each column that differs
   between the two, restore the `before` value only if the current value still equals `after`.
   Otherwise leave it and report the column, its current value and the value undo would have put back.
   This covers the survivor's own row (blank-filled fields, year, `provisional`) and its survivor-side
   rows (identifier `source`, list item `verified`, category item `source`, joined rejection notes).
   **`alternate_titles` is an array**: remove the titles the merge added, if still present, rather
   than comparing the whole column, so titles a later merge added survive (Claude's call).
   A survivor row the merge deleted (placeholder countries) is reinserted as in step 5.
7. **Rows the merge created** (`added`): delete them if they are still unchanged from `after`;
   otherwise leave and report.
8. Delete the two redirect rows the merge wrote (the "merged" and the "deleted" one for the source id).
9. Set the pair (source, target) on `duplicate_candidates` to `not_duplicate`, resolved now, by the
   caller, with the undo note. Steps 4 and 5 already put back the other pairs `RecordMerge` re-keyed or
   deleted and the `match_decisions` it repointed.
10. Mark the snapshot undone with the note and the report.

After commit, as the merger does: reindex both records, `Categories::AncestorReconciler` for both, review
summaries for both, recount `book_count` and `item_count` on the countries and categories involved, buy
link sync for both, ranking refresh for `affected_ranking_configuration_ids`, and the favorites list
rebuild. For an author, reindex the books whose authorship moved back.

**Dry run** does steps 1–10 inside the transaction and rolls it back, returning the report it would have
committed. No follow-ups run (Claude's call).

**Report.** `undo_report` and the API response list, per table: rows moved back, rows reinserted, rows
deleted from `added`, and everything held back, each with its reason (changed since, moved elsewhere,
unique clash). An empty "held back" list means the undo was complete.

**Age.** No limit beyond retention: because undo only puts back what is unchanged, an old undo is safe,
it just holds more back.

### The MCP tool

A new admin API endpoint with its OpenAPI entry, which the MCP server turns into `undo_merge`:

- Takes `item_type` (`book` or `author`), `id` (the **deleted** record's id, which is what an agent's
  report and the pair already name), `note` (required, why the merge was wrong, same limit as a pair
  note) and `dry_run` (default false, like the merge tools).
- Authorization: the same policy as merging (`destroy?` on the survivor).
- Responses: 200 with the restored record, the survivor and the report; 404 for no live snapshot; 422 for
  a survivor that no longer exists or a source id that is taken.
- Merge responses gain nothing new: the deleted id is enough to undo.

### Prompt and instruction changes

- `config/mcp/books/prompts/duplicates.md.erb`: replace "A wrong merge deletes a record and cannot be
  undone" with: a wrong merge can be undone with `undo_merge`; if you find you merged a pair you should
  not have, undo it at once with a note saying why, read the report, and list both in your final report.
  Keep "dismiss when you cannot show they are the same work": undo is the net, not a reason to merge on
  a guess.
- The admin MCP server instructions and `admin_usage.md` say merges are permanent; change that to
  "permanent except through `undo_merge`".

### Retention

A daily job deletes snapshots older than 90 days (builder picks the existing scheduling mechanism). The
Goodreads replay and `MergeUnknown` merge in bulk; their records are kept like any other.

### Fixing book 74265

The merge predates the snapshot table, so its record is built from the backup instead of captured:

1. Download `postgres_the_greatest_backup_20261218T120406Z.sql.gz` (taken 12:04 UTC, 12h39m before the
   merge) and restore it into a **new scratch database**, never `the_greatest_development`.
2. A one-off task reads 74265's rows from the scratch database in the shape the merger captures, as
   `before`. For the survivor, `before` and `after` hold only what the merge provably changed, so undo's
   rule leaves everything else on 2406 alone:
   - the columns the merger writes (`BLANK_FILLABLE`, `first_published_year`, `provisional`), with
     `after` = their current production values where those differ from the backup, and the
     `alternate_titles` entries that are 74265's titles;
   - `added`: only rows on 2406 that trace back to 74265 (category items copied from 74265's
     categories, alternate title records of 74265's titles). Nothing else added to 2406 since the
     backup is touched.
3. On production (in the web container), load the file as a `Books::MergeSnapshot` for 74265 → 2406,
   run `undo_merge` with `dry_run: true`, read the report, then run it for real.
4. Check 2406 afterwards: its own alternate titles, page range and year back as in the backup, and
   74265's three lists, editions and readers back on 74265.

Anything added to 74265 itself between the backup and the merge is not in the backup and stays on 2406;
the step-2 comparison with production will show whether there was any.

## Testing

- Round trip, the main test: for books and authors, build two records with rows in every captured table
  (including collisions of each kind the merger handles, and the foreign-key cascades), dump both
  records' rows, merge, undo, dump again, assert the dumps match (ids, foreign keys, values), plus
  redirects gone, pair `not_duplicate`, counter caches right.
- Chained merges: A into B, then C into B, undo A. B keeps C's filled fields, year, titles and upgraded
  identifier sources; the report lists anything held back.
- A change after the merge: edit a survivor field the merge filled, and a moved row; undo leaves the
  edits and reports the field.
- The coverage test above (associations and foreign keys).
- Refusals: no live snapshot, survivor merged away, source id taken; merge, undo, merge again works.
- Dry run commits nothing and returns the same report a real run then produces.
- A dry-run merge writes no snapshot; a merge that rolls back writes none.
- API controller tests for the endpoint (statuses, params), per project rules.
- No new page, so no Playwright test.

## Left to the builder

- Capture by reflection versus an explicit list per merger, as long as the coverage test holds.
- How the survivor-side table list is kept next to the merger code (a constant on each merger is the
  natural place).
- The exact JSON shape, how types round-trip (dates, jsonb, enums, arrays), and how restored rows are
  written (`insert_all`/`upsert_all` or per-row SQL), provided the follow-ups above run after commit.
- Retention job mechanics.
- Whether the one-off for 74265 is a rake task kept in the repo or a script in `tmp/`.
