# Book origin

Origin is the one country whose literature a book belongs to. It drives pages such as "The
Greatest French Books" and the regional collections (`/western`, `/non-western`, `/african`,
`/asian`, `/latin-american`). This doc covers what origin is, how the collections read it, the
cleanup tools, and the production runbook. The design reasoning is in
`docs/superpowers/specs/2026-12-14-book-origin-cleanup-design.md`.

## What origin is

A book has exactly one origin: a country (a nationality, current or historical), `Unknown`, or
`Multiple` (for example *One Thousand and One Nights*). It is stored as one row in
`books_book_countries` pointing at a `Books::Country`.

The rules are `Services::Ai::Tasks::Books::BookOriginTask::RULES`: the original language first,
then the author's nationality at first publication, and never a mixed nationality. The text of
`RULES` is not changed by this work.

Home-nation convention (owner decision, 2026-12-14):

- British means England and Great Britain as a whole, in any era. English is merged into British.
- Scottish and Welsh stay separate.
- Irish means the whole island of Ireland, before and after 1921. Northern Irish is merged into
  Irish.

`Unknown` and `Multiple` are placeholder countries. `Books::Country::PLACEHOLDER_SLUGS` lists
`unknown`, `multiple`, `mulitple`, `mixed` (the last two are retired spellings that the cleanup
merges into `multiple`), and `Books::Country.real` excludes them.

### Origin, setting and language are different things

- Origin: the country whose literature the book belongs to. `books_book_countries`.
- Setting: where the story takes place. Location categories. Not read by any collection.
- Original language: `original_language`. One input to the origin rules, not the origin itself.

A book set in Paris, written in English by a Canadian, has origin Canadian.

## Region labels and the collections

Each `Books::Country` carries at most one label in `labels`: `western`, `asian`, `african` or
`latin_american`. No label means none of the four. Western means every European nationality,
current or historical, plus American, Canadian, Australian and New Zealand. Latin American stays
its own label.

`Books::CollectionsRegistry` defines the collections. The African, Asian, Latin American and
Western collections are positive: a book is in one when any of its origins carries that label.

The Non-Western collection (`country_label: "western", exclude: true`) is handled by
`Books::RankedBooksQuery.with_collection`. A book is in it when it has an origin row whose
country is real and not tagged western, and has no origin row tagged western. `Unknown` and
`Multiple` alone do not qualify. The western-canon penalty uses the same idea (a book is western
if any origin is tagged western), so the page and the penalty agree.

The sixth collection (women authors) filters on author gender and does not read origin.

## The two YAML files

Both live in `web-app/config/books/` and both need owner sign-off before a production run.

| File | Read by | Purpose |
| --- | --- | --- |
| `country_cleanup.yml` | `books:countries:cleanup`, the weekly legacy sync (`CountryMigrator`, `BookCountryMigrator`), `Books::CountrySlugResolver` and `FilterParams` (301 redirects), `CountryLookup` | `merge:` (from slug to survivor slug) and delete lists. Retired slugs never come back through the sync, and public URLs for merged slugs redirect to the survivor. |
| `country_labels.yml` | `books:countries:labels` | One region slug (or `~`) per country. Countries not listed keep their labels. The header holds an OWNER REVIEW block of contested choices. |

Run `books:countries:labels` only after `books:countries:cleanup` has been applied, because the
labels file does not list the retired slugs.

## Tasks

All run from `web-app/`. Each is a dry run unless `APPLY=1` is set.

- `bin/rails books:countries:cleanup` merges and deletes countries per `country_cleanup.yml`.
  `MAP=path` overrides the file. A merge moves book and author links to the survivor (dropping
  duplicates), recounts `book_count`, reindexes the books and rewrites country ids stored in
  saved searches. A delete drops the country; author links on a mixed nationality are remapped to
  both parts. The dry run lists every action with its book, author and saved-search counts. With
  `APPLY=1` it also prints the ids of books left without an origin. Keep that list. Re-running is
  safe: finished slugs are skipped.
- `bin/rails books:countries:labels` sets region labels from `country_labels.yml`. `LABELS=path`
  overrides the file. The dry run prints the label changes, `missing_from_file` (countries the file
  does not mention, labels kept), `unknown_in_file` (slugs with no such country), and the lists
  whose western percentage crosses the penalty threshold, with before and after.
- `bin/rails books:origin:drop_placeholders` removes Unknown and Multiple from books that also have
  a real origin (dry run; `APPLY=1` writes) and prints the book ids.
- `bin/rails books:origin:codex_prompt` prints the Codex prompt (`OUT=path` writes it to a file).
  It covers every book with more than one origin row, plus the ids in `EXTRA_IDS=1,2,3` or
  `EXTRA_IDS_FILE=path`. It embeds the full `RULES` text, the home-nation convention, and the live
  list of allowed origins.

## `set_book_origin`

Admin MCP tool, `POST /api/v1/admin/books/:id/origin`, scope `books:admin:write`, handled by
`Services::Books::Origin::Replace`. Input: `id` and `country`, an existing country slug or name,
or `unknown` or `multiple`. In one transaction it replaces all of the book's origin rows with that
one row, and queues a search reindex. A name that matches no country is a 422 and writes nothing.
The response returns the old and the new origins. `get_admin_book` returns the current `origins`
read-only, so a worker can look before it writes.

## Keeping one origin

`Books::Book::Merger#merge_book_countries` no longer unions origins. The target's real origin
wins. The source's origin is used only when the target has none, or only `Unknown` or `Multiple`.
`Origin::Apply` and `set_book_origin` each write exactly one origin. There is no unique database
constraint on `books_book_countries.book_id` yet: its migration would fail on any leftover
multi-origin book, and a failed migration is an outage. Add it as its own change once the batch
has verifiably finished.

## Production runbook

Production is the master catalog, and this runs before the books cutover. The weekly
`data_migration:sync` keeps running and honours the cleanup map, so it does not re-create merged
or deleted countries.

Before step 1 and after step 9, record the books ranking and each list's western percentage so the
effect can be compared. The owner expects the rankings to move. Two exports:

- The "Download CSV" button on the books rankings page (a member gets the full ranked file; see
  `docs/features/csv-exports.md`).
- `OUT=<path> bin/rails books:countries:western_baseline` prints `list_id,name,percentage_western`
  for every list the western penalty applies to. Capture it before step 1 and again after step 9
  (the label recalculation). The diff of the two files is the full western shift. The
  `books:countries:labels` dry run's crossings section does not show it: the english to british
  merge alone moves hundreds of books into a western country, and that only appears in the
  baseline diff.

0. Snapshot dev (`bin/snapshot-dev-db.sh --label pre-origin-cleanup`) and rehearse the cleanup and
   labels steps there first.
1. Deploy the branch. The `/non-western` filter fix helps on its own.
2. Take a database snapshot. Deletions cannot be undone.
3. The owner signs off `config/books/country_cleanup.yml`.
4. `bin/rails books:countries:cleanup` (dry run, read it), then
   `APPLY=1 bin/rails books:countries:cleanup`. Keep the printed "Book ids left without an
   origin". Sanity check the dry run first: in dev it had 49 actions and 0 skipped. A skipped slug
   in production means slugs drifted from the map; stop and investigate before APPLY (the sync
   remap also matches on slug). Right after the APPLY, purge the Cloudflare cache for the books
   site (merged-slug 301s and collection pages); step 10 purges again at the end.
5. `bin/rails books:origin:drop_placeholders` (dry run, read it), then
   `APPLY=1 bin/rails books:origin:drop_placeholders`. It removes Unknown and Multiple from books
   that also have a real origin: the real country is the answer, so these need no judging. In dev
   this was 212 of the 594 multi-origin books left after the cleanup (215 rows). Books whose only origins are
   placeholders, and books with two real countries, are left alone.
6. `EXTRA_IDS=<those ids> OUT=<path> bin/rails books:origin:codex_prompt`.
7. Run the Codex batch from that prompt against production through the admin MCP server. Each
   book gets one `set_book_origin` call.
8. The owner signs off `config/books/country_labels.yml`, resolving the OWNER REVIEW block at its
   top. Then `bin/rails books:countries:labels` (dry run; read the crossings), then
   `APPLY=1 bin/rails books:countries:labels`.
9. Recalculate weights, then rankings, for every books ranking configuration that carries a
   `percentage_western` penalty (on the admin Penalties page, open the penalty and see which
   configurations use it; normally the primary books global configuration). On each
   configuration's admin show page, open Actions and press "Recalculate List Weights"
   (`BulkCalculateWeightsJob`). Wait for it to finish, then press "Refresh Rankings"
   (`Services::RankingConfigurations::RequestRefresh`). Weights first, because the ranking reads
   them. Do this on purpose; do not wait for a side effect to trigger it. (The index page's
   "Bulk Calculate Weights" button does the same for several selected configurations at once.)
10. Purge the Cloudflare cache for the books site (admin "Purge Cache" button).

After the next weekly sync:

- Re-run `books:countries:cleanup` and `books:countries:labels` as dry runs. Both should have
  nothing to do.
- Re-run `books:origin:codex_prompt`. It should print `0 books in the prompt` on stderr.

### Dev rehearsal results

Run on 2026-12-14 against a fresh production restore (ranking configuration 8). Weights and
rankings were not recalculated in dev.

| Step | Result |
|---|---|
| Before | 256 countries, 24 tagged western, 664 books with more than one origin. `/non-western`: 3,061 books, none with a western origin (the filter fix alone removes them) |
| Cleanup dry run | 49 actions, 0 skipped, 36 books predicted to be left without an origin. Largest: `english → british` (743 books, 584 authors, 51 saved searches) |
| Cleanup apply | Same 49 actions in about 17 seconds. A second apply: 0 actions, 49 skipped |
| Integrity after cleanup | 207 countries; no retired slug left; no saved search with a dangling country id; every `book_count` correct |
| Codex prompt | 594 multi-origin books plus the 36 cleanup ids = 630 books. 214 of the 594 are a real country plus Unknown or Multiple (84 "American + Unknown"); the largest real pairs are American + British (77) and American + Canadian (30) |
| Placeholder drop | 215 placeholder rows on 212 books dropped. A second run: 0. Codex prompt after it: 425 books (389 multi-origin + the 36 cleanup ids) |
| Labels dry run | 73 label changes, 0 missing, 0 unknown, 30 lists crossing the 90% threshold (all upward; some are Eastern European or Nordic lists, e.g. Big Read (Bulgarian), the Nordic Council Literature Prize). A second apply: 0 changes |
| After | 62 countries tagged western. `/non-western`: 2,281 books. Western baseline over 669 lists: 40 crossed 90% upward and 1 downward; median 94% → 95%; lists at or above 90%: 460 → 499 |
