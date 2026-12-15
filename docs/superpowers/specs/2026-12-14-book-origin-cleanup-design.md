# Book origin cleanup and the non-western collection — design

Status: draft, 2026-12-14. Not yet approved.

## Why

A Discord user reported that **Greatest Non-Western Canon Books** (`/non-western`) is mostly
Western books, and it is. In dev (ranking configuration 8), about half of its top 50 are books
such as *Hamlet*, *Jane Eyre*, *Frankenstein*, *The Hobbit*, *The Iliad* and *The Bible*.

## What "origin" means (owner's intent, already encoded)

Origin exists to build pages like "The Greatest French Books". It is **the single country whose
literature the book belongs to**, decided by `Services::Ai::Tasks::Books::BookOriginTask::RULES`:
the original language first, then the author's nationality at first publication, and never a mixed
nationality. A book has **exactly one** origin: a nationality, `Unknown`, or `Multiple` (for
*One Thousand and One Nights*). The prompt's own Rushdie example resolves to British, so
*Midnight's Children* is British. These rules do not change in this work.

Origin is `Books::Book` → `books_book_countries` → `Books::Country`. It is separate from the
setting (location categories) and from `original_language`. `Books::Country.labels` holds the
region tags (`western`, `asian`, `african`, `latin_american`), which the six collections and the
western-canon penalty read.

## What is wrong (measured in dev, 2026-12-14)

1. **The filter is inverted.** `Books::RankedBooksQuery.with_collection` with `exclude: true`
   keeps a book if *any* of its countries lacks `western`. *Jane Eyre* is "English, British";
   English is untagged, so it qualifies. 136 of the page's 3,245 books also carry a western
   country, and they rank high. The penalty already uses the opposite rule (a book is western if
   *any* origin is tagged western), so the two definitions disagree. Legacy had the identical bug
   (`Country.without_label("western")`), and the port copied it.
2. **Unknown and Multiple count as non-western.** 121 books on the page have only those.
3. **Books with more than one origin.** This breaks the one-origin rule. Catalog-wide: 663 books
   have more than one `book_countries` row, and 458 have two or more real ones (not counting
   Unknown or Multiple). Most are "English, British"; some are plainly wrong (*A Confederacy of
   Dunces*: Irish, American). Both legacy and current enrichment write one country, so these rows
   are old legacy data. Current enrichment (`Origin::Apply`) never overwrites a real origin, so it
   cannot repair them.
4. **The country list is dirty.** 256 rows, built by legacy's `find_or_create_by!(name:)` on
   whatever the AI returned:
   - book titles saved as countries: Baburnama, Celestine, Gulistan, Hibakusha, Hobomok, Kaddish,
     Krakatoa, Maurice, Torregreca, Umbertina, Ushant, Zibaldone
   - forbidden mixed nationalities: British-American, Iranian-American, Korean American,
     Korean-American, Mexican-American
   - non-answers: Mixed, Mulitple (a typo for Multiple)
   - duplicate pairs: Argentine/Argentinian, New Zealand/New Zealander, Austro Hungarian/
     Austro-Hungarian, Botswana/Botswanan, Burkinabe/Burkinabé, Equatoguinean/Equatorial Guinean,
     Hong Kong/Hong Konger, Kazakh/Kazakhstani, Kyrgyz/Kyrgyzstani, Lao/Laotian, Nepalese/Nepali,
     Saudi/Saudi Arabian, Somali/Somalian, Uzbek/Uzbekistani, Vatican/Vatican City,
     Filipino/Philippine, Burmese/Myanmar, Chadian/Tchadian, Arab/Arabic
5. **Region tags are incomplete.** 123 of 256 countries have no tag. Anything untagged counts as
   non-western: English, Welsh, New Zealand, Icelandic, Catalan, Polish, Hungarian, Romanian,
   Ukrainian and others. The same gap keeps Korean, Filipino, Turkish, Iranian, Lebanese,
   Argentine, Jamaican and Trinidadian books off the Asia and Latin America pages.

## Goals

- `/non-western` lists only books whose single origin is a real country that is not tagged
  western.
- Every book has exactly one origin row (a country, `Unknown` or `Multiple`).
- The country list holds only real nationalities (current or historical) with no duplicates, and
  every real one carries its region tag.
- The Africa, Asia and Latin America pages gain the books the tag gaps hid.

## Non-goals

- Changing the origin rules or the origin enrichment pipeline.
- Location categories (setting) and `author_countries`. Author origins have the same kinds of
  junk, but they feed no collection page. That is a separate cleanup.
- The western-canon penalty's algorithm (the binary 90% cliff).
- Global Canon.

## Anti-goals

- Keeping wrong data to protect the rankings. The owner expects this work to move the rankings and
  accepts that (2026-12-14): correct data comes first. The recalculation is still run on purpose,
  not left to happen as a side effect.
- Codex inventing countries. The tool accepts only existing ones.
- Breaking indexed URLs. Merged-away slugs redirect.
- Building an automated re-judging pipeline for a one-off batch.

## Constraints

- **Production is the master catalog.** `data_migration:sync_init` ran on 2026-10-10. Every fix
  has to land in production, and dev fixes do not carry over.
- **This ships to production now, before the cutover** (owner, 2026-12-14). The weekly
  `data_migration:sync` keeps running until the cutover. Legacy gets no new books any more
  (Goodreads import is off), so the sync brings in no new origins. Edits to existing books' origins
  stick, because `BookCountryMigrator` only touches books above the watermark. The one thing it
  would undo: `CountryMigrator` walks every legacy country and re-inserts any id it lacks, so
  merged and deleted countries come back as empty rows. Those rows are not harmless: country search
  (`Books::CountrySearchQuery`) lists them, and a re-created `english` slug would shadow its
  redirect. Section 2 closes this.
- **Country slugs are public URLs:** `/written-by/:country_id/authors` and the filter paths.
- **Derived data to keep correct:** `books_countries.book_count` (the merger already recounts it
  for book merges), the books search index (`country_ids`), and the penalty, which reads tags.
- **The admin MCP server acts on production.**

## Approaches considered

- **A — chosen.** A new admin MCP tool, `set_book_origin`, plus a Codex prompt. Codex judges each
  book under the existing rules and writes the answer through the tool. The code is small,
  works directly against production, and the tool stays useful for later fixes.
- B — add a "replace" mode to the `books.origin` enrichment queue. This gets leases, required
  sources and held low-confidence answers, but it is far more machinery than a one-off batch
  needs.
- C — Codex writes a CSV and a one-off script applies it in production. The least code, but it
  adds a manual production step and leaves no tool for the next fix.

## Design

### 1. Filter fix

In `with_collection`, `exclude: true` means: the book has an origin row whose country is real
(not `unknown` or `multiple`) and not tagged with the label, **and** no origin row tagged with the
label. Positive collections (`with_label`) are unchanged. Check the other readers of the same
semantics (`Books::FilterFacetsQuery`, `Books::GlobalCanonQuery`, the collection count queries) so
the facet counts match the page.

### 2. Country merge and cleanup

- A `Books::Country` merge service: it moves `book_countries` and `author_countries` to the
  survivor, drops duplicate links, recounts `book_count`, and reindexes the affected books.
- **The sync reads the same merge map** (keyed by slug; legacy ids are preserved, so a legacy row
  is matched by its slug). In sync mode, `CountryMigrator` skips every country the map merges or
  deletes, and `BookCountryMigrator` sends a link to a merged country to its survivor, or drops it
  when the country was deleted. Both changes are small, and are removed along with the rest of
  the sync after the cutover.
- The public country routes redirect merged slugs to the survivor's slug.
- A rake task with a dry run applies a checked-in merge map (`from slug → to slug`, or delete).
  It is idempotent, so it can run in dev first and then in production.
- Junk entries (book titles, mixed nationalities, Mixed) are **deleted, not merged**. Their books
  lose that origin and join the Codex batch. `Mulitple` merges into `Multiple`.
- **Survivors follow `CountryLookup::ALIASES`** (my call). It already maps Argentine to
  Argentinian, New Zealander to New Zealand, Persian to Iranian, Philippine to Filipino, South
  Korean to Korean, Saudi Arabian to Saudi, and so on. Where it says nothing, the name with more
  books survives. Wherever the merge map merges a pair, `ALIASES` is updated to match.
- **Author links on deleted countries are remapped, not destroyed** (my call). An author tagged
  with a mixed nationality ("Korean-American") gets both parts, the way `AuthorCountryMigrator`
  already splits them; authors can hold several nationalities. Links to a book-title country are
  dropped, since they are wrong anyway. The dry run lists every author link it would change.
- **The builder audits all 256 rows, not just the lists above.** The full merge map goes to the
  owner for sign-off before it is applied in production. Deletions cannot be undone there, so take
  a snapshot first.

### 3. `set_book_origin` MCP tool

`set_book_origin(id, country)`: `country` is an existing country slug or name, `unknown` or
`multiple`. It replaces all of the book's origin rows with that one row, in a transaction, through
the same destroy-and-write step as `Origin::AcceptDisagreements`, and queues a search reindex. A
name that does not exist is a 422 that lists nothing and writes nothing. It returns the old and
new origins. It is admin-only, like the other admin tools. `get_admin_book` gains a read-only
`origins` field, so a worker can see the current origins first.

### 4. The Codex batch

A rake task prints the prompt, so the country list in it is the live one at the time:

- the full `BookOriginTask::RULES` text, word for word
- the allowed origins (every country name after cleanup, plus Unknown and Multiple)
- the book ids: every book with more than one origin row, plus every book left with no origin by
  the junk deletions
- the instructions: read the book with `get_admin_book`, research it, call `set_book_origin`
  once, never invent a name; if no listed country fits, use Unknown and say why in its log

Codex runs it against production through the admin MCP server.

### 4a. Keeping it at one origin (my call: a rule from now on, not a one-time cleanup)

The owner's intent is one origin per book, so the paths that create two are fixed too:

- `Books::Book::Merger#merge_book_countries` stops unioning origins. The target's real origin
  wins. The source's origin is used only when the target has none, or only Unknown or Multiple.
  Read the book merger rules before touching it.
- `set_book_origin` and `Origin::Apply` already write exactly one origin.
- A unique database constraint on `books_book_countries.book_id` is out of scope. Its migration
  would fail on any leftover multi-origin book, and a failed migration is a production outage. It
  can be its own small change once the batch has verifiably finished.

### 5. Region tags

**Take the impact baseline before step 2** (my call). The merges, the deletions and the Codex
rewrites also change `percentage_western` (a "Japanese, American" book that becomes Japanese stops
being western). Weights can also be recalculated without anyone asking:
`Services::Lists::GenerateUserFavorites` queues `BulkCalculateWeightsJob` whenever a new ranked
list appears. So snapshot each list's western percentage and the top 100 before any production
change, and compare against the result after everything.

**The tag list is an owner sign-off gate** (my call). Each country keeps a single label. No new
label is added. A real country that fits none of the four (for example a Pacific nation) stays
untagged, which puts it on `/non-western` and on no regional page. The builder proposes the full
list, including the contested cases (Israeli, Arab, Egyptian and North Africa, Soviet, Ottoman,
Yugoslav), and the owner approves it before it is applied.

Tag the real countries that have no tag. Before applying, report what the western tags change:
which lists cross the 90% penalty threshold, and the before/after top 100. Then apply the tags,
run `CalculateWeights` and the rankings recalculation deliberately, and purge the edge cache.

### Order in production

All in production now, without waiting for the cutover:

1. Build, review and deploy the code (1–3, 4a, plus the sync change). The filter fix helps on its
   own straight away. Rehearse the data steps below in dev.
2. Baseline snapshot (list western percentages and the top 100) plus a database snapshot.
3. The owner signs off the merge map.
4. Country cleanup: dry run, then apply.
5. The Codex batch.
6. The owner signs off the tag list.
7. Impact report, then apply the tags.
8. Recalculate weights and rankings.
9. Purge the edge cache.

After the next weekly sync, check that no merged or deleted country came back and no book gained a
second origin.


## Left to the builder

- Where the merge map and the tag list live (a YAML under `config/` or `db/data`).
- The exact redirect mechanism for the public country routes.
- Test shape. Every new public method is tested, and the filter fix gets a regression test built
  from the *Jane Eyre* case ("English, British" must not appear on `/non-western`).

## Decided with the owner

- **Home nations (decided 2026-12-14):** British covers England and Great Britain as a whole,
  in any era (English merges into British). Scottish and Welsh stay separate. Irish covers the
  whole island of Ireland before and after 1921 (Northern Irish merges into Irish). The printed
  prompt adds this convention on top of `RULES`, and `CountryLookup` is updated to match
  (`england` → British, `northern ireland` → Irish).
- **What counts as western (proposed, approved with this doc):** every European nationality,
  current or historical, plus the anglophone settler countries already tagged (American,
  Canadian, Australian) and New Zealand. That brings in Central and Eastern Europe, the Balkans,
  the Baltics, Ukraine, Belarus, Iceland and the small European states, and historical states
  such as Soviet, Yugoslav, Czechoslovak, Austro-Hungarian and Byzantine. Ottoman is not
  western. The reason: Russian, Czech and Greek are already western, and the literary "Western
  canon" means the European tradition as a whole, so a line through the middle of Europe has no
  basis. Latin American stays its own label, as it is today. The full tag list still goes to the
  owner for sign-off (section 5), and that is where edge cases such as Cypriot (tagged Asian
  today), Turkish, Georgian and Armenian get settled.
