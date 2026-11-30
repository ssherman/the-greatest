# Identifier provenance

Every books-domain identifier (`Books::Book`, `Books::Edition`, `Books::Author`, `Books::Series`)
records who attached it in `identifiers.source`. Music and games rows are `null`.
Spec: `docs/superpowers/specs/2026-10-16-book-verification-design.md`, section 1.

| Source | Meaning | Written by |
|---|---|---|
| `legacy` | came from the legacy app, or was there before provenance | legacy migrators, `data_migration:sync`, `EditionIdentifierBackfill`, `identifiers:mark_legacy` |
| `open_library` | Open Library tied it to the book | the book and author importers' Open Library providers, the verification pass (stages 1-2: work keys it adds or confirms, and edition identifiers) |
| `worldcat` | a WorldCat record agreeing on title, author and year | the verification pass (stage 3) |
| `goodreads_import` | copied from a Goodreads export row or page by our own matcher | member Goodreads imports, the replay's identifier fixes |
| `amazon` | the live Amazon product API | `AmazonEditionUpserter` (edition identifiers) and `Services::Books::AmazonBookIdentifiers` (book-level `books_work_*`) |
| `wikidata`, `viaf` | author enrichment | `FactSheet` via `ApplyWikidata` / `ApplyViaf`, `RestoreIdentifier` |

**Trust.** `Identifier.verified` is `open_library` and `worldcat`. Nothing else is trusted, `null`
included. The existing finders still read every identifier; only new code reads `verified`.

**Writers set it on new rows only.** An importer or enrichment that finds the row already there
leaves its source alone, so a re-run never downgrades a verified row. The book importer's
`query_identifier_source:` (default `goodreads_import`) names the source of the identifiers its
caller passed in; only the Goodreads import passes any today. A new books writer must set a
source: `test/lint/identifier_source_test.rb` scans every Ruby file under `app/` and `lib/` (music,
games and movies code excepted), reads chained calls as one statement, and fails on a write that
says neither `source:` nor `.source =`.

**The verification pass's stage 1** marks the key it settles on `open_library`, including a stored key it
confirms (also on abstain), and the duplicate and author keys it adds. Its revert puts the old keys
back as `legacy`.

**Merges** keep one row per value, with the more trusted source (`Identifier.trust_rank`: verified,
then any other source, then `legacy`, then `null`).

**The one-time marking.** `bin/rails identifiers:mark_legacy` marks every books-domain row with no
source `legacy` (batches of 10,000), then relabels `open_library` the keys the verification pass's stage 1 (the old OL key backfill)
wrote or confirmed (rows whose outcome is `confirmed`, `updated`, `replaced` or `keyed`). It prints
how many it marked per identifiable type, then the totals. Safe to re-run. Until it runs, a
books-domain `null` means `legacy`.

## Rejected identifiers

An admin who proves a value belongs to a different work removes it with `remove_book_identifier`,
which records a `Books::IdentifierRejection` (book, family, normalised value, the admin's `note`, and
the rows it removed). Spec: `docs/superpowers/specs/2026-11-29-permanent-identifier-removal-design.md`.

**What it covers.** The book and all its editions, in every form of the same identity: an ISBN-13, its
ISBN-10, its EAN-13 and its ASIN are one rejection (`Services::Books::IdentifierRejections::Key`).
Work and edition keys for Goodreads, Open Library, OCLC, Wikidata, LibraryThing, Google and Bookshop
each have their own family. A Goodreads id keys on its digits, so the bare id, a slug
(`56269269-this-thing-between-us`) and a page URL are one rejection.

**Who honours it.** `Identifier` itself refuses a rejected value on a book or edition (the backstop:
no writer can put it back). Writers check first so they skip quietly instead of failing:
Open Library, verification, Wikidata and replay writers, the legacy sync and the edition backfill
(through `IdentifierRejections::Index`), the Goodreads ledger and repair (the ledger records the pair
as "rejected"), and Amazon import (a product whose own ASIN is rejected is skipped entirely).
`add_book_identifier` answers 422. A rejected Wikidata QID or Open Library work key stops the whole
path that treats that record as the book's: no facts, fills, authors, duplicate flags or harvested
editions come from it. A rejected Goodreads id works the same way: the enrichment step never picks or
follows that page, and `GoodreadsEnrichment::Apply` given such a page applies nothing (no year, pages,
genres, series or ISBNs) and records a `nothing_to_apply` ledger row whose identifier fact says
"rejected".

**Buy links.** Removing or restoring an ISBN, EAN or ASIN enqueues `Books::IdentifierRejectionBuyLinksJob`.

**Merges.** The survivor takes the source's rejections. The drop is two-sided: either book's
rejection is dropped when the other book or its editions hold that value. Each drop is reported in the
`identifier_rejections_dropped` warning and logged as
`event=identifier_rejection_dropped book_id=… family=… value=… merged_into=…` (the Goodreads replay
merges without reading the warnings, so the log line is its only trace). When both books rejected the
same key, the survivor keeps one rejection with both notes and both sets of removed rows. Removed rows
the source book itself held are rewritten to the survivor, so a later restore puts them back there.

**Restore.** `restore_book_identifier_rejection` deletes the rejection, then puts the removed rows back
with their original type, value and source. A row is skipped and reported when its holder is gone, its
edition now belongs to another book, or the holder already has it.

**Not covered.** Authors, series, music and games: `remove_author_identifier` stays a plain delete.
