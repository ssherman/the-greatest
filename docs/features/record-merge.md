# Record Merge

## Overview

Record merge lets an admin fold one duplicate record ("source") into another ("target"),
transferring the source's associations and user-owned data onto the target and then destroying
the source. It replaces the old workflow of deleting the duplicate outright, which silently
discarded everything attached to it — identifiers, list entries, personal-list entries, images,
categories, and more.

`Music::{Album,Artist,Song}::Merger` shipped this pattern first. It has since been ported to games
(`::Games::Game::Merger`, `app/lib/games/game/merger.rb`), authors (`::Books::Author::Merger`,
`app/lib/books/author/merger.rb`), and books (`::Books::Book::Merger`,
`app/lib/books/book/merger.rb`) — every domain, and both book-side record types, now have a
merger. Each port carries departures the music mergers don't have — moving associations the music
mergers drop on the floor, and checking search-indexing suppression before writing an index
request. For the full three-domain design, including the per-association table for books, see
`docs/superpowers/specs/2026-08-23-record-merge-design.md`.

An admin reaches it from a game's admin show page via a "Merge" button, gated on delete permission
(moderator role and above) rather than the lower write permission other actions on that page use —
merge deletes a record, so it needs the same permission delete does. The button opens a modal that
searches for the duplicate to merge in, then submits to the game's `execute_action` route, which
dispatches to `Actions::Admin::Games::MergeGame` and from there to the merger. An author's admin
show page offers the same button, dispatching via the author's own `execute_action` route to
`Actions::Admin::Books::MergeAuthor` instead, and a book's admin show page offers it too, dispatching
to `Actions::Admin::Books::MergeBook`.

## Calling the merger

```ruby
result = ::Games::Game::Merger.call(source: duplicate_game, target: canonical_game)
result = ::Books::Author::Merger.call(source: duplicate_author, target: canonical_author)
result = ::Books::Book::Merger.call(source: duplicate_book, target: canonical_book)
```

All three return the same `Result = Struct.new(:success?, :data, :errors, keyword_init: true)`:

- `success?` — `true` if the merge committed.
- `data` — the target game (with merged data) on success, `nil` on failure.
- `errors` — an array of messages on failure, empty on success.

A self-merge (`source.id == target.id`) is rejected before any transaction opens. Every other
failure — a validation error, a unique-constraint violation, anything else raised mid-merge —
rolls the whole transaction back and is reported the same way, so a failed merge always leaves
both records exactly as they were before the call.

## Conflict-resolution patterns

Every association the merger moves falls into one of three patterns:

- **Repoint** — no unique constraint can collide, so the foreign key is just reassigned to the
  target. `external_links` and `child_games` (games' own `parent_game_id`) are repoints.
- **Repoint-or-drop** — a unique index exists on (parent, some other column). If the target
  already has a row for that column's value, the source's row is discarded instead of colliding;
  otherwise it's repointed. `identifiers` (on identifier type + value), `game_platforms` (on
  platform), and `descriptions` (on kind/locale/source/source_name) all follow this shape.
- **Repoint-or-merge** — same collision check as repoint-or-drop, but the losing row carries a
  payload worth salvaging before it's discarded. `list_items` promotes the surviving row to
  `verified: true` if either side was verified; `game_companies` ORs `developer`/`publisher`
  rather than letting one row's flags overwrite the other's (see below).

`category_items` is a variant of repoint-or-drop that copies rather than moves: the target gets a
`find_or_create_by(category_id:)` and the source's own row simply dies with it, since a
`CategoryItem` carries no state worth preserving beyond the link itself.

## Transaction boundary

One `ActiveRecord::Base.transaction` wraps: collecting the affected ranking configurations (for
mergers whose rankings derive from lists — games and books; the author merger has no such step,
see "Author-specific rules" below), every association move, scalar
reconciliation, `target.save!`, and `source.destroy!`. Reindexing the
target and scheduling ranking jobs both happen **after** that transaction commits, never inside
it — `perform_async`/`perform_in` write to Redis immediately, and a transaction rollback cannot
undo a Redis write. A job scheduled inside the transaction and then rolled back would wake up
describing a merge that never happened.

This ordering is also why `#collect_affected_ranking_configurations` runs first, before any
association is touched: `source.destroy!` cascades and deletes the source's own `ranked_items`, so
once that happens there is no way to recover which ranking configurations the source used to
belong to. The set has to be captured before the transaction does anything else.

Unindexing the source is automatic and needs no code here — `SearchIndexable`'s own
`after_commit :queue_for_unindexing` fires when `source.destroy!` commits. The target's own
reindex is not automatic in the same way (nothing guarantees `target.save!` runs, or that it's
enough — a merge changes what's *linked* to the target, like companies and categories, without
necessarily changing an attribute on the target row itself), so the merger queues it explicitly.
That queuing checks `Services::BooksMigration.search_indexing_suppressed?` first, matching what
`SearchIndexable`'s own callbacks already do — the intent is to stay silent during a bulk
migration, not to add index requests `SearchIndexable` itself would have suppressed.

### `success?` means "the merge committed" — not "reindexing and ranking also succeeded"

Reindexing the target and scheduling ranking jobs are real, fallible I/O — `SearchIndexRequest.create!`
hits the database, and `perform_async`/`perform_in` write to Redis — running after the transaction
has already committed. If either raises (a Redis blip, a database hiccup), the merge itself is not
undone: it can't be, the transaction is already closed, the source is already destroyed. Reporting
that as a failed merge would be actively misleading — an admin would see "Failed to merge games"
about a merge that in fact happened, and a retry would then fail with "Game not found" because the
source no longer exists.

So `#run_post_commit_steps` wraps both calls in their own rescue, separate from `#call`'s own
rescue ladder (which still guards the transaction itself, and is unchanged). A post-commit failure
is logged via `Rails.logger.error` and recorded in `stats[:post_commit_error]`; it does **not**
flip `success?` to `false` or populate `errors`. This is a deliberate divergence from the three
music mergers, which have no equivalent guard today: `reindex_target_album`/`reindex_target_artist`
and `schedule_ranking_recalculation` in `Music::{Album,Artist,Song}::Merger` already do real I/O
(`SearchIndexRequest.create!`, `perform_async`/`perform_in`) inside `call`'s own rescue ladder, so a
Redis or database blip there reports `success?: false` for a merge that already committed — the
same failure mode this games merger closes. That defect is live in music today; fixing it is a known
follow-up, deliberately out of scope here — this branch scoped music to the authorization change
only (see "Merge requires delete permission" in the design doc).

## Games-specific rules

- **`developer`/`publisher` are OR'd, not overwritten**, when both games share a company. A
  source row marking a company as publisher-only carries information the target's row may not
  have; ORing keeps both flags instead of letting the target's row silently win.
- **`child_games` must be repointed**, not left alone. The association is `dependent: :nullify`,
  so if the merger did nothing, destroying the source would nullify every one of its children's
  `parent_game_id` and orphan the whole subtree. Repointing them onto the target keeps the
  subtree intact.
- **A target that is itself a child of the source is nullified, not self-parented.** If the
  target's `parent_game_id` pointed at the source, repointing it "to the target" would make the
  target its own parent — a cycle. The merger detects this case and clears the target's
  `parent_game_id` instead.

## Author-specific rules

- **Books are reindexed explicitly, and the ids are collected before any write.** A book's search
  document embeds `author_names` and `author_ids`, so every book the duplicate authored changes
  when its authorship moves. `Books::Author#queue_books_for_reindexing` cannot do this job: it
  fires only on a *name* change, and only over the source's books, which are about to be
  reassigned. The merger captures `source.book_ids` before repointing anything and bulk-inserts a
  `SearchIndexRequest` per book after the transaction commits, in batches of 1,000 to stay well
  under PostgreSQL's bind-parameter cap. Books whose duplicate link was *dropped* are in that set
  too — they used to carry both authors and now carry one.
- **`book_authors` move with `delete_all` + `update_all`, not per-record saves.** Colliding rows
  are deleted via a subquery first, then the rest are repointed in one statement. Both bulk
  operations skip `Books::BookAuthor`'s own `after_commit` reindex hook, which is the point: the
  merger owns the fan-out and does it once per book rather than once per link.
- **Ranking recalculation is requested, not queued.** List-based mergers request
  `RequestRefresh.call_for_ids(affected ids, delay: 5.minutes)`, because their rankings derive from
  lists. Author rankings derive from *book* rankings, so the author merger requests a refresh of
  `Books::Authors::RankingConfiguration.default_primary` with the same delay. There is consequently
  no `collect_affected_ranking_configurations` step in this merger, and no ordering constraint
  about running it first. (The converse also holds: a *book* merge gets author recalculation
  because `RefreshJob` requests it when the books primary lands.)
- **`credits` are deduped by the merger or not at all.** `books_credits` has no unique index, so
  the `(creditable_type, creditable_id, role)` key is enforced in application code. Two rows
  crediting the same person as translator of the same edition is exactly the duplicate a merge
  should remove, and nothing downstream would reject it.
- **Relationships are dropped in two cases, in both directions.** A relationship pointing at the
  survivor would become a self-relation, which `Books::AuthorRelationship`'s `no_self_reference`
  validation rejects — and since that raise happens inside the transaction, leaving it in place
  would roll the entire merge back. One the survivor already holds would violate the
  `(from_author_id, to_author_id, relation_type)` unique index. Direction is meaningful, so a
  surviving relationship in one direction is never treated as a duplicate of one in the other.
- **Authors are not listable.** There is no `list_items` or `user_list_items` on `Books::Author`,
  so the personal-saved-list caveat in the games modal has no author equivalent and is absent from
  the author modal by design, not by omission.

## Books-specific rules

- **`book_authors` and `credits` transfer only onto a book that has none of its own — otherwise
  they are dropped, not repointed.** Whether the survivor already had authors or credits is
  captured once, before any write, so the gate decision and the report of what didn't transfer
  read the same state. The reason is what duplicate books usually *are*: a bad import whose
  `book_authors` point at duplicate **author** rows, not the same author rows the survivor's do.
  Transferring them unconditionally would leave the survivor crediting the same person twice — on
  the public page, in `author_names` in the search index, and in author rankings, which derive
  from an author's books. Merging the duplicate author first sidesteps the gate entirely, because
  `book_authors` then dedupe on `author_id` automatically once both books share one author row.
  `credits` are gated independently of authors, since a book can legitimately have one without the
  other.
- **Reviews move with `delete_all` + `update_all`, plus one explicit recalculation.** `Review` has
  an `after_commit :recalculate_summary`, so repointing reviews one at a time would fire a
  recalculation per row — an N-recalculation callback storm for a book with any real review count.
  The merger instead deletes the colliding rows (one user reviewed both books) via a subquery,
  bulk-repoints the rest with `update_all`, and calls
  `Services::Reviews::SummaryRecalculator.recalculate("Books::Book", target_book.id)` itself, once,
  inside the transaction. Both bulk operations skip the model callback on purpose; the explicit
  call is what replaces it.
- **Editions must move before the source is destroyed — not, as it might seem, before
  `default_edition_id` is filled.** The merger has exactly one persistence point,
  `target_book.save!`, and it runs after both the association moves and scalar reconciliation, so
  the relative order of "move editions" and "fill `default_edition_id`" has no observable effect on
  its own. What actually matters: `books_editions.book_id` is `dependent: :destroy` on
  `Books::Book`, and `books_books.default_edition_id` is a foreign key to `books_editions` with
  `on_delete: :nullify` at the database level. If an edition were still owned by the source when
  the source is destroyed, the database would delete it and nullify *any* row's
  `default_edition_id` that pointed at it — including the survivor's, even though `save!` had
  already committed that value. Moving the editions across first empties the source's `editions`
  association before the destroy cascades, so there is nothing left for it to delete.
- **`books_series.representative_book_id` has no inverse association on `Books::Book` and must be
  repointed by hand.** It's an inbound foreign key — `Books::Series` points at a representative
  book, not the other way around — declared `on_delete: :nullify`. Left alone, destroying the
  source would silently blank the series' representative instead of following the book to its new
  home, and nothing on the `Books::Book` side would surface that it had happened.
- **`Books::BookCountry` moves via `destroy!`, not `delete_all`, on its drop branch.** It declares
  `counter_cache: :book_count` on `Books::Country`. A raw `delete_all` bypasses the callback that
  decrements that counter, permanently overcounting the country once the link is gone.
- **The duplicate's title is absorbed into `alternate_titles`.** Folding one title spelling into
  another is often the point of the merge, and the deleted spelling should stay findable. The
  source's `title` and its own `alternate_titles` are added to the survivor's, deduped, with the
  survivor's own title excluded. `alternate_titles` is GIN-indexed and feeds `as_indexed_json`, so
  the survivor's post-commit reindex picks it up.
- **`book_kind` and `amazon_enriched_at` are deliberately excluded from blank-fill.** `book_kind`
  is a NOT NULL enum with a default, so it is never blank — there's nothing for blank-fill to do.
  `amazon_enriched_at` is excluded on purpose even though it can be blank: it marks that the Amazon
  lookup already ran for that book, and a merge hands the survivor a batch of newly absorbed
  editions Amazon has never seen. Filling a blank timestamp from the duplicate would mark the
  survivor "done" and let the enrichment sweep skip exactly the book that most needs it.

**Corrections are deliberately dropped, not migrated.** `Books::Book` includes `Correctable`
(`has_many :corrections, as: :correctable, dependent: :destroy`), so the source's corrections die
with it — this is a decision, not an oversight. Measured against the 455 book corrections in
development, 29 (6.4%) mention duplication or merging ("Same as 10369", "Delete. Duplicate of
…/books/123"), and that rate understates the picture at merge time: a duplicate report is
frequently *why* an admin merges a record in the first place, so the corrections attached to a book
about to be merged skew more duplicate-heavy than the corpus average. A merge is the admin actioning
those reports; repointing them would leave stale "this is a duplicate" rows in the pending queue for
a book that is no longer a duplicate of anything. The accepted cost is real: the other 93.6% are
substantive fixes (nationality, cover image, publication date), and those are lost along with the
duplicate reports when the source is destroyed — there's no rule that separates the two, since
duplicate reports are free-text notes indistinguishable in structure from any other correction.
Music and games behave identically for the same reason, and that is correct behavior for them too,
not a gap to backport a fix into.

**Every book merge queues a full rebuild of the generated favorites list.** After the transaction
commits, alongside the reindex and ranking jobs, the merger calls
`GenerateUserFavoritesListsJob.perform_async("Books::UserList")`, which rebuilds the domain-wide
generated list "Our Users' Favorite Books of All Time" from scratch. This is not optional cleanup —
see the next bullet for why the merge cannot leave that list alone.

**`merge_list_items` deliberately skips the auto-generated favorites list rather than repointing
its rows.** That list's `list_items` belong to the generator, which rewrites them nightly from the
underlying user favorites — and this merge has already moved those via `merge_user_list_items`.
Writing to a `ListItem` on an auto-generated list directly would raise against the model's own
guard and turn an admin merge into a 500, so the merger skips it instead. Skipping it does leave
that one list a row short until it's rebuilt, which is exactly what the queued
`GenerateUserFavoritesListsJob` above fixes — only a full rebuild produces the correct combined
score, voter_count and position for the survivor.

**Book merge queues no author reindex fan-out.** This is the converse of the author merger's own
special case above: `Books::Author#as_indexed_json` embeds no book data, so unlike a book's search
document (which embeds `author_names` and `author_ids`, and so needs every affected book
re-indexed), an author's document is unaffected by which books it's credited on. There is nothing
to fan out to. Author **rankings** still recalculate, though — not because the book merger
schedules them, but because `RefreshJob` requests them when the books primary lands.

### Redirects (books)

`Books::Book::Merger` and `Books::Author::Merger` record `source → survivor` in
`record_redirects` inside the merge transaction, before the destroy, so the books
legacy sync never brings a merged-away legacy book or author back. See
`docs/features/books-legacy-sync.md`.

The old site's addresses (`/books/<id>`, `/items/<id>`, `/books/<id>/ranking_details`,
`/authors/<id>`, `/authors/<id>/all_books`) follow these rows to the survivor
(`Books::LegacyRecordLookup`), so a merge does not break an indexed legacy URL. A deleted
record's address is a 404.

## Undo (books)

A book or author merge can be reversed. Inside the merge transaction, `Books::Book::Merger` and
`Books::Author::Merger` save one `Books::MergeSnapshot` row (table `books_merge_snapshots`): the
source's row and everything its destroy would delete or null, and the survivor's rows the merge
touches, as `before`, `after` and `added` JSON. A merge that rolls back leaves no row and a dry run
writes none.

`Services::Books::UndoMerge` uses it on one rule: it puts back only what the merge changed and
nobody has touched since. Whatever was edited, moved or removed after the merge stays as it is and
is listed under `report.held_back`. The deleted record comes back, the survivor loses what it took,
and the pair becomes `not_duplicate` with the undo's note so the duplicate checks do not raise it
again. When the two are the same work and the merge only kept the wrong record (a translation instead
of the English edition), `same_work: true` puts the pair back in the queue, pending and unclaimed,
so it can be merged again the right way round; the note then stays on the snapshot only. Follow-up work (reindexing, ranking recalculation) is queued as it is for a merge.

The tool is `undo_merge` (`POST /api/v1/admin/books/merge_undos`, scope `books:admin:merge`): `item_type`
(`book` or `author`), `id` (the deleted record's id), `note` (1 to 1,000 characters), `dry_run` and `same_work`.
No snapshot waiting is a 404; a survivor that is gone, or a source id taken again, is a 422.

Snapshots are kept for 90 days and a daily job deletes older ones. Music and games merges have no undo.

## Scalar reconciliation

The target's own non-blank values always win — there is no field-level "pick a winner" UI.
Reconciliation only fills in what's missing:

- **Blank-fill**: `description` and `series_id` are copied from the source only if the target's
  own value is blank.
- **Earliest wins**: `release_year` takes the lower of the two games' years, if the source has one
  at all.
- **`parent_game_id`** is filled from the source only when the target's own is blank, the target
  is not itself a `main_game` (a main game can't have a parent at all), and doing so wouldn't
  create a cycle back through the target's own ancestry.

For authors the blank-filled fields are `sort_name`, `birth_year`, `death_year`, `gender` and
`description`. `kind` and `exclude_from_rankings` are deliberately excluded: `kind` is NOT NULL
with a default so it is never blank (and folding a pseudonym into a person must not turn the
person into a pseudonym), and `exclude_from_rankings` is a NOT NULL boolean defaulting to false —
`false.present?` is `false`, so blank-filling it would let a duplicate's `true` silently drop the
survivor out of the rankings.

Authors also **absorb names**: the duplicate's `name` and its own `alternate_names` are added to
the survivor's `alternate_names`, deduped, with the survivor's own name never listed among them.
This is often the point of the merge — folding "J.R.R. Tolkien" into "J. R. R. Tolkien" should
leave the deleted spelling findable. `alternate_names` is GIN-indexed and feeds `as_indexed_json`,
so the survivor's post-commit reindex picks it up.

Games have no `alternate_titles` column, so unlike authors and books, there is no name absorption
here. Books blank-fill `subtitle`, `sort_title`, `book_length`, `page_range`, `word_count`,
`description`, `original_language_id` and `default_edition_id`; `book_kind` and
`amazon_enriched_at` are excluded, for the reasons given under "Books-specific rules" above. Books
also absorb the duplicate's title, the same way authors absorb names — see "Books-specific rules".
The survivor's `book_length` re-derives when `page_range` or `word_count` is filled from the source, unless the length itself is filled in the same save.

## Testing

`test/lib/games/game/merger_test.rb` mirrors the shape of the music merger tests: fixture
`ranked_items` are cleared in `setup` for the games under test (the fixture file has a row for
every game, and Sidekiq runs inline in tests, so leaving them in place would schedule real jobs).
Every repoint-or-{drop,merge} rule is tested on both branches — the source's row moving across,
and the source's row being dropped or merged because the target already had the colliding value —
since testing only the transfer branch is how this kind of rule silently degrades into a plain
repoint and starts raising `RecordNotUnique` in production.

`test/lib/books/author/merger_test.rb` follows the same shape with two additions specific to
authors. `Services::RankingConfigurations::RequestRefresh.call` is stubbed in `setup`: the author merger
requests a delayed refresh through it, and because Sidekiq runs inline in tests, an unstubbed
merge would run a real ranking calculation in every test. And the two reindex tests call a
`neutralize_scalar_confound` helper first — scalar reconciliation nearly always dirties the target
(absorbing the duplicate's name alone does it), and the resulting `target.save!` fires
`SearchIndexable`'s own `after_commit`, creating exactly the `index_item` row those tests mean to
attribute to the merger's explicit reindex. Without the helper they pass against a merger that
does no reindexing at all.

`test/lib/books/book/merger_test.rb` carries the same `neutralize_scalar_confound` shape as the
author test, with a second, independent confound layered in: two of the fixture books used across
these tests differ by category, so `merge_category_items`' `find_or_create_by!` creates real
`CategoryItem` rows on the target, and `CategoryItem#queue_item_for_reindexing` — an `after_save`
unrelated to `SearchIndexable`, and one that does not check
`Services::BooksMigration.search_indexing_suppressed?` at all — queues its own `index_item` request
for each one. The reindex tests stub that hook too, so the only index request left standing is the
merger's own explicit call.

## Related documentation

- `docs/superpowers/specs/2026-08-23-record-merge-design.md` — the full three-domain design:
  per-association tables for the `Books::Book` merger and the `Books::Author` merger, the reasoning
  behind each departure from the music pattern, and the increment breakdown.
- `app/lib/music/album/merger.rb`, `app/lib/music/artist/merger.rb`, `app/lib/music/song/merger.rb`
  — the prior art this pattern is ported from.
