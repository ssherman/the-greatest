# Book origin cleanup Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make `/non-western` list only books whose single origin is a real, non-western country,
and give the catalog the tools to reach one origin per book: a country merge and cleanup map, a
`set_book_origin` admin MCP tool for a Codex batch, complete region tags, and a sync that cannot
undo any of it.

**Architecture:** Two checked-in, owner-approved YAML files drive the data work:
`config/books/country_cleanup.yml` (merges and deletions) and `config/books/country_labels.yml`
(region tags). Services under `app/lib/services/books/countries/` read them, with a dry run by
default and an idempotent apply. The weekly legacy sync, the public country URLs and
`CountryLookup` all read the same cleanup map, so a merged country stays merged everywhere. The
per-book re-judging is done by Codex, through a new admin MCP tool, from a prompt printed by a
rake task.

**Tech Stack:** Rails 8, Minitest + fixtures + Mocha, the OpenAPI-driven admin MCP catalog
(`config/api/v1/admin_openapi.yaml` → `Mcp::Catalog`), rake.

**Spec:** `docs/superpowers/specs/2026-12-14-book-origin-cleanup-design.md`

## Global Constraints

- Origin is one row per book: a country, `Unknown` or `Multiple`. Placeholder slugs:
  `unknown`, `multiple`, `mulitple`, `mixed`.
- `BookOriginTask::RULES` text is not changed.
- Home nations: British = England and Great Britain, any era; Scottish and Welsh separate; Irish
  = the whole island of Ireland, before and after 1921.
- Western = every European nationality, current or historical, plus American, Canadian,
  Australian and New Zealand. Latin American stays its own label. One label per country, no new
  label.
- Ships to production now. The weekly `data_migration:sync` keeps running until the cutover and
  must not re-create a merged or deleted country.
- Never `delete_all` on `books_book_countries`: `Books::BookCountry` has
  `counter_cache: :book_count`. Use `destroy!`, or recount with `Books::Country.reset_counters`.
- Run from `web-app/`. Before claiming a task is done: `bin/rails test <files>` and
  `bundle exec standardrb <files>`. Before the branch is done: the full `bin/rails test` and
  `bundle exec standardrb`. A clean run emits no new warnings.
- Root-anchor `::Books::` inside the `Api::V1::Admin::Books` and `Services::Books` namespaces.
- Generators are for models, controllers, jobs and components. This plan adds none of those
  except one API controller: create it with `bin/rails generate controller
  api/v1/admin/books/book_origins --skip-routes --no-helper --no-assets`, then replace the body.

## Review Focus

1. **A book with both a western and a non-western origin** ("English, British", or "British,
   Indian") must not appear on `/non-western` before the Codex batch has run. Task 1 pins it.
2. **An old country URL** (`/the-greatest-books/written-by/english/authors`) must 301 to the
   survivor's URL after the merge, not 404, and a URL naming both `english` and `british` must
   collapse to one. Task 6 pins both.
3. **Re-running the cleanup or the label task** after a partial or complete apply changes nothing
   and reports nothing left to do. Tasks 4 and 8 pin it.
4. **The weekly sync after the cleanup** must not re-create `english` or any deleted country, and
   must send a legacy link to a merged country to its survivor. Task 7 pins it.
5. **Codex sending a merged-away or misspelled name** ("English", "english ", "Persian") to
   `set_book_origin` gets a 422 and nothing is written; a correct name in another case
   ("british") works. Task 2 pins it.

---

### Task 1: The non-western filter excludes any book with a western origin

**Files:**
- Modify: `web-app/app/models/books/country.rb` (constant + scope)
- Modify: `web-app/app/lib/books/ranked_books_query.rb` (`with_collection`, exclude branch)
- Modify: `web-app/app/lib/services/books/country_lookup.rb:44` (`PLACEHOLDERS` points at the model constant)
- Test: `web-app/test/lib/books/ranked_books_query_test.rb`, `web-app/test/models/books/country_test.rb`

**Interfaces:**
- Produces: `Books::Country::PLACEHOLDER_SLUGS = %w[unknown multiple mulitple mixed].freeze`;
  `scope :real, -> { where.not(slug: PLACEHOLDER_SLUGS) }`. Later tasks use both.

- [ ] **Step 1: Write the failing tests** in `ranked_books_query_test.rb`, next to the existing
  "a negated country-label collection…" test. Create the countries and links inline
  (`Books::Country.create!(name:, slug:, labels:)`, `Books::BookCountry.create!(book:, country:)`).
  Use `books_books(:of_mice_and_men)` (japanese) as the control that stays.

```ruby
test "non-western drops a book that also has a western origin" do
  # The Jane Eyre case: "English" (untagged) + a western country.
  english = ::Books::Country.create!(name: "English", slug: "english", labels: [])
  ::Books::BookCountry.create!(book: books_books(:war_and_peace), country: english) # war_and_peace is already french (western)
  ids = Books::RankedBooksQuery.call(ranking_configuration: @rc, collection: collection("non-western")).map(&:item_id)
  refute_includes ids, books_books(:war_and_peace).id
end

test "non-western drops a book whose only origins are placeholders" do
  # crime_and_punishment: give it only unknown + a new "multiple" row (remove its fixture links first with destroy!)
  # assert it is not in the non-western results
end

test "non-western keeps a book with a placeholder and one real non-western origin" do
  # of_mice_and_men (japanese) + unknown → included
end

test "non-western keeps a book from an untagged real country" do
  # a book linked only to countries(:algerian) (labels []) → included
end
```

- [ ] **Step 2: Run them, expect the first two to fail**

Run: `bin/rails test test/lib/books/ranked_books_query_test.rb`
Expected: 2 failures ("Expected [...] to not include ..."); the other two pass.

- [ ] **Step 3: Implement.** Add the constant and `real` scope to `Books::Country` (one model
  test: `real` excludes each placeholder slug and keeps `french`). In `with_collection`, the
  `exclude: true` branch becomes: the book has an origin in
  `Books::Country.real.without_label(label)` **and** no origin in
  `Books::Country.with_label(label)`. Use two `BookCountry … .select(:book_id)` subqueries
  (`where(item_id: …).where.not(item_id: …)`); positive collections stay as they are. Set
  `CountryLookup::PLACEHOLDERS = ::Books::Country::PLACEHOLDER_SLUGS`.

- [ ] **Step 4: Run the query, model, facet and lookup tests**

Run: `bin/rails test test/lib/books/ranked_books_query_test.rb test/models/books/country_test.rb test/lib/books/filter_facets_query_test.rb test/lib/services/books/country_lookup_test.rb`
Expected: all pass. `FilterFacetsQuery` builds on `RankedBooksQuery`, so its counts follow
without changes.

- [ ] **Step 5: Commit** — `git commit -m "Non-western collection excludes books with any western origin"`

---

### Task 2: `set_book_origin` admin MCP tool

**Files:**
- Create: `web-app/app/lib/services/books/origin/replace.rb`
- Modify: `web-app/app/lib/services/books/origin/accept_disagreements.rb:58-61` (call `Replace`)
- Create (generator, then replace the body): `web-app/app/controllers/api/v1/admin/books/book_origins_controller.rb`
- Modify: `web-app/config/routes.rb` (next to `post "books/:id/cover"` at ~825)
- Modify: `web-app/config/api/v1/admin_openapi.yaml` (new path `/api/v1/admin/books/{id}/origin`, operationId `setBookOrigin`; request schema `BookOriginRequest`; response schema `AdminBookOriginWrite`; add `origins` to `AdminBookDetail`)
- Modify: the `BookDetailResource` behind `get_admin_book` (`grep -rn "class BookDetailResource" web-app/app`) to add `origins`
- Modify: `web-app/config/mcp/books/admin_usage.md` (name the tool with the other single-book tools)
- Test: `web-app/test/lib/services/books/origin/replace_test.rb`, `web-app/test/controllers/api/v1/admin/books/book_origins_controller_test.rb`, `web-app/test/lib/mcp/admin_catalog_test.rb` (count 108 → 109, add `set_book_origin`), `web-app/test/controllers/api/mcp_admin_controller_test.rb` (`WRITE_TOOLS` gains `set_book_origin`), the existing `books_controller_test.rb` show test (asserts `origins`)

**Interfaces:**
- Produces: `Services::Books::Origin::Replace.call(book:, country:) -> Result` with
  `data: {previous: Array<String>, current: String, changed: Boolean}` (sorted country names).
  It locks the book, destroys every `book_countries` row with `destroy!`, creates one for
  `country`, and creates `SearchIndexRequest.create!(parent: book, action: :index_item)` when
  anything changed. Same country already sole → `changed: false`, no writes.
- Produces: tool `set_book_origin`, `POST /api/v1/admin/books/:id/origin`, body `{country}`,
  scope `books:admin:write`, policy `::Books::BookPolicy#update?`.
- Produces: `get_admin_book` → `data.origins: [String]` (country names, sorted).

- [ ] **Step 1: Write the failing service tests**: replaces two origins with one and returns
  `previous: ["English", "French"]`, `current: "French"`, `changed: true`; repeating the call
  returns `changed: false` and creates no `SearchIndexRequest`; `book_count` on the removed
  country drops (`reload.book_count`).

- [ ] **Step 2: Write the failing controller tests**, modelled on `book_covers_controller_test.rb`
  (same host, `write_token`, `assert_api_response_conform(status:, api: :admin)`):
  - `{country: "Japanese"}` → 200, `data: {book_id, previous, current: "Japanese", changed: true}`
  - `{country: "japanese"}` and `{country: " Japanese "}` → 200 (name or slug, case and whitespace insensitive)
  - `{country: "Unknown"}` and `{country: "multiple"}` → 200 (placeholders are allowed answers)
  - `{country: "Englishh"}` → 422, the detail names the value and says to use a name from the allowed list; `book_countries` unchanged
  - missing `country`, a non-string, or an unknown field → 400
  - unknown book id → 404; a token without `books:admin:write` → 403

- [ ] **Step 3: Run them, expect failures** (`NameError` for `Replace`, 404 for the route)

Run: `bin/rails test test/lib/services/books/origin/replace_test.rb test/controllers/api/v1/admin/books/book_origins_controller_test.rb`

- [ ] **Step 4: Implement** `Replace`, then the controller. Country resolution:
  `::Books::Country.where("lower(name) = :v OR slug = :v", v: value.strip.downcase).first`. No
  aliases on purpose: a merged-away name must fail. Log one line, like
  `BookCoversController#log` (`event=api_admin_book_origin`). Then the route, the OpenAPI path
  (the `x-mcp.description` says: one existing country name, `Unknown` or `Multiple`; replaces
  every origin the book has; a name not in the catalog is a 422 and nothing changes; read the
  book's `origins` with `get_admin_book` first), the `origins` field, and `AcceptDisagreements`
  calling `Replace` inside its existing transaction (its tests must stay green unchanged).

- [ ] **Step 5: Run the touched suites**

Run: `bin/rails test test/lib/services/books/origin test/controllers/api/v1/admin/books test/lib/mcp/admin_catalog_test.rb test/controllers/api/mcp_admin_controller_test.rb`
Expected: all pass, including the OpenAPI conformance and the "valid JSON Schema" catalog test.

- [ ] **Step 6: Commit** — `git commit -m "Add set_book_origin admin MCP tool"`

---

### Task 3: The book merger keeps one origin

Read `/home/shane/.claude/projects/-home-shane-dev-the-greatest/memory/book-merger-rules-hub.md`
and the notes it links before touching the merger.

**Files:**
- Modify: `web-app/app/lib/books/book/merger.rb:400` (`merge_book_countries`)
- Test: `web-app/test/lib/books/book/merger_test.rb`

**Interfaces:**
- Consumes: `Books::Country.real` (Task 1).

- [ ] **Step 1: Write the failing tests**:
  - target French, source Japanese → the target keeps only French; the source link is destroyed; `japanese.book_count` drops
  - target Unknown only, source Japanese → the target ends with only Japanese (Unknown removed)
  - target with no origin, source Japanese → the target gets Japanese
  - `@stats[:book_countries]` counts the links moved (0, 1, 1 in the three cases)

- [ ] **Step 2: Run them, expect the first two to fail.**
  Run: `bin/rails test test/lib/books/book/merger_test.rb`

- [ ] **Step 3: Implement.** If the target has any `real` origin: destroy every source link.
  Otherwise destroy the target's placeholder links, then move the source's links (skip one the
  target already has). Always `destroy!`/`update!`, never raw deletes. Keep the counter-cache
  comment.

- [ ] **Step 4: Run** `bin/rails test test/lib/books/book/merger_test.rb test/lib/books/book` — all pass.

- [ ] **Step 5: Commit** — `git commit -m "Book merger keeps a single origin"`

---

### Task 4: Country cleanup map, merge and delete services, rake task

**Files:**
- Create: `web-app/config/books/country_cleanup.yml`
- Create: `web-app/app/lib/services/books/countries/cleanup_map.rb`
- Create: `web-app/app/lib/services/books/countries/merge.rb`
- Create: `web-app/app/lib/services/books/countries/delete.rb`
- Create: `web-app/app/lib/services/books/countries/cleanup.rb`
- Create: `web-app/lib/tasks/books/countries.rake`
- Test: `web-app/test/lib/services/books/countries/{cleanup_map,merge,delete,cleanup}_test.rb`, `web-app/test/tasks/books/countries_rake_test.rb` if the repo has rake tests (`ls web-app/test/tasks`); otherwise the service tests are enough

**Interfaces:**
- Produces: `Services::Books::Countries::CleanupMap.load(path = DEFAULT_PATH)` with
  `DEFAULT_PATH = Rails.root.join("config/books/country_cleanup.yml")`, and on the instance:
  `merges -> Hash{String => String}` (from slug → survivor slug), `deletions -> Hash{String => Array<String>}`
  (slug → author re-link slugs), `retired?(slug) -> Boolean` (merged or deleted),
  `survivor_slug(slug) -> String | nil` (nil for deleted or unknown). `load` raises
  `ArgumentError` naming the problem when a survivor is itself retired, or a slug is both merged
  and deleted.
- Produces: `Merge.call(from:, into:) -> Result` (`data: {books_moved:, books_deduped:, authors_moved:}`),
  `Delete.call(country:, authors_to: []) -> Result` (`data: {books_unlinked:, authors_relinked:, book_ids:}`),
  `Cleanup.call(map: CleanupMap.load, apply: false) -> Result` with `data: {actions: [{slug:, action: :merge|:delete, into:, books:, authors:}], skipped: [slug], book_ids_left_without_origin: [Integer]}`.
  A slug not in the database is `skipped` (already done, or not present in this environment), never an error.
- Produces: rake `books:countries:cleanup` (dry run; `APPLY=1` applies; `MAP=path` overrides the file).

- [ ] **Step 1: Write `config/books/country_cleanup.yml`** with this content (the slugs were
  measured in dev on 2026-12-14). A comment at the top says the owner signs it off before
  production, and that it is read by the cleanup, the sync, the public country URLs and
  `CountryLookup`'s guard test.

```yaml
merge:
  english: british
  northern-irish: irish
  argentine: argentinian
  new-zealander: new-zealand
  persian: iranian
  south-korean: korean
  philippine: filipino
  saudi-arabian: saudi
  vatican-city: vatican
  hong-kong: hong-konger
  botswana: botswanan
  myanmar: burmese
  tchadian: chadian
  somalian: somali
  uzbekistani: uzbek
  kyrgyzstani: kyrgyz
  laotian: lao
  nepali: nepalese
  kazakh: kazakhstani
  equatorial-guinean: equatoguinean
  burkinabe-f490d6f0-40e4-4b18-ae9d-ba4ca37dc323: burkinabe
  austro-hungarian-75a65147-d33d-4e0d-819b-d6d939e651cd: austro-hungarian
  genevan: swiss
  arabic: arab
  mulitple: multiple
  mixed: multiple
delete:
  # mixed nationalities: authors get both parts
  british-american: [british, american]
  iranian-american: [iranian, american]
  korean-american: [korean, american]
  korean-american-f7b2d2c8-899b-4532-ac6f-2385213f4b86: [korean, american]
  mexican-american: [mexican, american]
  # book titles and words saved as countries by legacy's AI
  baburnama: []
  celestine: []
  gulistan: []
  hibakusha: []
  hobomok: []
  kaddish: []
  krakatoa: []
  maurice: []
  torregreca: []
  umbertina: []
  ushant: []
  zibaldone: []
  # languages, religions and regions, not nationalities: books are re-judged
  hebrew: []
  yiddish: []
  latin: []
  jewish: []
  african: []
  caribbean: []
```

- [ ] **Step 2: Write the failing tests** (fixtures + inline countries; a temp YAML via `Tempfile` for `CleanupMap`):
  - `CleanupMap`: reads both sections; `retired?("english")`; `survivor_slug("english") == "british"`; `survivor_slug("krakatoa")` is nil; raises on `{merge: {a: b, b: c}}` and on a slug in both sections
  - `Merge`: a book on both `english` and `british` ends with only `british` (`books_deduped: 1`); a book only on `english` moves; author links move the same way; both `book_count`s are right afterwards; the `english` row is gone; one `SearchIndexRequest` per moved or deduped book
  - `Delete`: book links are destroyed and their ids returned; an author on `korean-american` ends on `korean` and `american` (no duplicates if they already had one); the row is gone
  - `Cleanup`: the dry run writes nothing and reports actions with counts; `apply: true` performs them in the file's order (merges, then deletions); a second `apply: true` returns no actions and every slug `skipped`; `book_ids_left_without_origin` lists only books that end with no origin row
  - `Cleanup` refuses to run (failure Result, nothing written) when a survivor slug does not exist in the database

- [ ] **Step 3: Run them, expect failures.** Run: `bin/rails test test/lib/services/books/countries`

- [ ] **Step 4: Implement** the four services and the rake task. Each `Merge`/`Delete` runs in one
  transaction. Recount with `::Books::Country.reset_counters(id, :book_countries)` after moving
  links with `update_columns` or `update!`. The rake task prints one line per action, a total,
  and the `book_ids_left_without_origin` count. It reminds you to run Task 9's prompt task next.
  Follow `lib/tasks/genre_cleanup.rake` for the shape (`abort` on failure).

- [ ] **Step 5: Run** `bin/rails test test/lib/services/books/countries` — all pass.

- [ ] **Step 6: Commit** — `git commit -m "Add country cleanup map and merge/delete services"`

---

### Task 5: `CountryLookup` agrees with the cleanup map

**Files:**
- Modify: `web-app/app/lib/services/books/country_lookup.rb` (`ALIASES`, `COUNTRY_NAMES`, `HISTORICAL`)
- Test: `web-app/test/lib/services/books/country_lookup_test.rb`

**Interfaces:**
- Consumes: `CleanupMap.load` (Task 4).

- [ ] **Step 1: Write the failing tests**:
  - guard: every target name in `ALIASES`, `COUNTRY_NAMES` and `HISTORICAL` has a slug (`name.parameterize`) that `CleanupMap.load.retired?` is false for
  - `from_text(["English"])` and `from_text(["England"])` match `British`; `from_text(["Northern Irish"])` matches `Irish`; Wikidata `Q179876`, `Q21` and `Q26` map to `British`, `British` and `Irish` (create the `british`/`irish` rows inline if no fixture has them)

- [ ] **Step 2: Run, expect failures.** Run: `bin/rails test test/lib/services/books/country_lookup_test.rb`

- [ ] **Step 3: Implement.** `COUNTRY_NAMES`: `england` → British, `northern ireland` → Irish. `HISTORICAL`: `Q179876` and `Q21` → British, `Q26` → Irish. `ALIASES` gains `english` → British, `northern irish` → Irish, `south korean` stays → Korean, and an alias for every other merged-away name (`hong kong` → Hong Konger, `vatican city` → Vatican, `myanmar` → Burmese, and so on). Update the comment above `COUNTRY_NAMES`: the home nations are kept apart except England, which is British.

- [ ] **Step 4: Run** the lookup tests plus `test/lib/services/books/origin` — all pass.

- [ ] **Step 5: Commit** — `git commit -m "CountryLookup follows the country cleanup map"`

---

### Task 6: Merged country URLs redirect to the survivor

**Files:**
- Create: `web-app/app/lib/books/country_slug_resolver.rb`
- Modify: `web-app/app/lib/books/filter_params.rb` (`resolve_countries`, like `resolve_categories`)
- Test: `web-app/test/lib/books/country_slug_resolver_test.rb`, `web-app/test/lib/books/filter_params_test.rb`, the ranked-items integration test that covers category redirects (`grep -rln "redirect" web-app/test/controllers/books | xargs grep -l "category"`)

**Interfaces:**
- Consumes: `CleanupMap#survivor_slug` (Task 4).
- Produces: `Books::CountrySlugResolver.call(slug) -> Books::Country | nil` (live slug → that row;
  merged slug → survivor row; deleted or unknown → nil). `FilterParams::Result#redirect` is true
  when a category **or** a country slug was resolved through a merge.

- [ ] **Step 1: Write the failing tests**:
  - resolver: `french` → french; a merged slug (a temp map mapping `francais` → `french`, stubbed with `CleanupMap.stubs(:load)`) → french; `krakatoa` → nil
  - `FilterParams.call(country_id: "francais")` → countries `[french]`, `redirect?` true; `"francais,french"` → `[french]` (deduped), `redirect?` true; `"nope"` raises `UnknownFilter`
  - integration: `GET /the-greatest-books/written-by/francais/authors` → 301 to `/the-greatest-books/written-by/french/authors`

- [ ] **Step 2: Run, expect failures.** Run: `bin/rails test test/lib/books/country_slug_resolver_test.rb test/lib/books/filter_params_test.rb`

- [ ] **Step 3: Implement** the resolver and `resolve_countries` (returns `[records, redirected]`, deduped and sorted by slug). `Result.redirect` becomes `category_redirect || country_redirect`. The controller already 301s on `redirect?` to the canonical path built from the resolved records: confirm by reading `Books::RankedItemsController`, and add nothing if so.

- [ ] **Step 4: Run** the three test files plus `test/controllers/books` — all pass.

- [ ] **Step 5: Commit** — `git commit -m "Redirect merged country slugs to their survivor"`

---

### Task 7: The legacy sync honours the cleanup map

**Files:**
- Modify: `web-app/app/lib/services/books_migration/country_migrator.rb` (`upsert_row`)
- Modify: `web-app/app/lib/services/books_migration/book_country_migrator.rb` (`preload_context`, `build_rows`)
- Modify: `web-app/app/lib/services/books_migration/author_country_migrator.rb` (same mapping)
- Test: `web-app/test/lib/services/books_migration/{country,book_country,author_country}_migrator_test.rb`

**Interfaces:**
- Consumes: `CleanupMap#retired?`, `#survivor_slug` (Task 4).

- [ ] **Step 1: Write the failing tests**, in sync mode, following each file's existing sync tests
  (they show how legacy rows are stubbed):
  - `CountryMigrator`: a legacy row whose slug the map retires is not inserted; a legacy row that is not retired is still inserted
  - `BookCountryMigrator`: a legacy link to a merged country's legacy id is written to the survivor's id; a link to a deleted country is dropped (no raise, not counted); a book that ends up with two links to the survivor gets one
  - `AuthorCountryMigrator`: same two cases for authors; a deleted mixed nationality maps to its `authors_to` countries
  - non-sync (full migration) mode is unchanged: the map is not applied

- [ ] **Step 2: Run, expect failures.** Run: `bin/rails test test/lib/services/books_migration/country_migrator_test.rb test/lib/services/books_migration/book_country_migrator_test.rb test/lib/services/books_migration/author_country_migrator_test.rb`

- [ ] **Step 3: Implement.** In `preload_context`, build `legacy_id → survivor_id | :drop` from
  `LegacyBooks::Country.where(slug: map.merges.keys + map.deletions.keys).pluck(:id, :slug)`,
  only when `sync`. Survivor ids come from `::Books::Country.where(slug: …)`. The
  `@country_ids` membership check runs after mapping. Add a one-line class comment in each file
  saying the mapping goes with the sync at cutover.

- [ ] **Step 4: Run** `bin/rails test test/lib/services/books_migration` — all pass.

- [ ] **Step 5: Commit** — `git commit -m "Legacy sync maps retired countries to their survivors"`

---

### Task 8: Region tags file, impact report and apply

**Files:**
- Create: `web-app/config/books/country_labels.yml`
- Create: `web-app/app/lib/services/books/countries/labels.rb`
- Modify: `web-app/app/models/books/list.rb:69` (`percentage_western` takes the western country ids)
- Modify: `web-app/lib/tasks/books/countries.rake` (add `labels`)
- Test: `web-app/test/lib/services/books/countries/labels_test.rb`, `web-app/test/models/books/list_test.rb`

**Interfaces:**
- Produces: `Books::List#percentage_western(western_country_ids: ::Books::Country.with_label("western").select(:id))`.
  The default keeps every existing caller unchanged.
- Produces: `Services::Books::Countries::Labels.call(path: DEFAULT_PATH, apply: false) -> Result`,
  `data: {changes: [{slug:, from: Array, to: Array}], missing_from_file: [slug], unknown_in_file: [slug], crossings: [{list_id:, name:, before: Float, after: Float}]}`.
  `crossings` covers the non-`location_specific` lists ranked under any books ranking
  configuration whose penalties include a `percentage_western` one, and lists those whose
  percentage crosses `Rankings::WeightCalculatorV1::PERCENTAGE_WESTERN_THRESHOLD` in either
  direction. Apply sets `labels` (`[label]` or `[]`) and leaves rows missing from the file alone.
- Produces: rake `books:countries:labels` (dry run prints all four sections; `APPLY=1` applies; `LABELS=path` overrides).

- [ ] **Step 1: Draft `config/books/country_labels.yml`** from dev after Task 4's cleanup has run
  there: one `slug: label` line per surviving country (`western`, `asian`, `african`,
  `latin_american`, or `~` for untagged), sorted by slug. A throwaway `bin/rails runner` script
  in the scratchpad writes the draft; the file is then edited by hand. Rules:
  - `western`: every European nationality, current or historical (including Soviet, Yugoslav, Czechoslovak, Austro-Hungarian, Byzantine, Roman, Greek, Norman, Catalan, Galician, Faroese, Manx, Icelandic, Maltese, Liechtensteiner, Andorran), plus American, Canadian, Australian, New Zealand
  - `asian`: Asia including the Middle East, Central Asia and the Caucasus (keep Georgian, Armenian and Azerbaijani as they are today), plus Turkish, Iranian, Sumerian, Israelite
  - `african`: Africa including North Africa (as today)
  - `latin_american`: Spanish-, Portuguese- and French-speaking Latin America and Caribbean (as today, plus Mayan)
  - `~`: `unknown`, `multiple`, and anything that fits none of these (Hawaiian, Native American)
  - an `# OWNER REVIEW` block at the top lists the contested rows with the draft's choice and one line of reasoning: Israeli (`asian`), Cypriot (`western`, moved from asian), Arab (`~`, spans Africa and Asia), Andalusian (`western`), Greenlandic (`western`), and the English-speaking Caribbean (Jamaican, Trinidadian, Barbadian, Bahamian, Antiguan, Grenadian, Saint Lucian, Guyanese, Belizean: `latin_american` or `~`, draft says `~`)

- [ ] **Step 2: Write the failing tests**:
  - `percentage_western(western_country_ids: …)` counts against the given ids; the default matches today's result
  - `Labels` dry run: reports a change for a country whose label differs, `missing_from_file` for a DB country not in the file, `unknown_in_file` for a file slug not in the DB, and a crossing for a fixture list that moves from below 90 to at or above 90 when a country becomes western; nothing is written
  - `apply: true` writes the labels; a second run reports no changes

- [ ] **Step 3: Run, expect failures.** Run: `bin/rails test test/lib/services/books/countries/labels_test.rb test/models/books/list_test.rb`

- [ ] **Step 4: Implement.** `Labels` computes `after` with the western ids the file would produce.

- [ ] **Step 5: Run** both files plus `test/lib/rankings` — all pass.

- [ ] **Step 6: Commit** — `git commit -m "Add country region labels file and impact report"`

---

### Task 9: The Codex prompt task

**Files:**
- Create: `web-app/app/lib/services/books/origin/codex_prompt.rb`
- Modify: `web-app/lib/tasks/books/countries.rake` (or `enrich.rake` if origin tasks live there; check `grep -n "origin" web-app/lib/tasks/books/*.rake`), task `books:origin:codex_prompt`
- Test: `web-app/test/lib/services/books/origin/codex_prompt_test.rb`

**Interfaces:**
- Consumes: `BookOriginTask::RULES`, `Books::Country`, the `set_book_origin` and `get_admin_book` tool names (Task 2).
- Produces: `Services::Books::Origin::CodexPrompt.call -> Result`, `data: {prompt: String, book_ids: Array<Integer>}`.
  `book_ids` = every book with more than one `book_countries` row, plus every book with none,
  sorted. Rake prints the prompt to stdout and the count to stderr; `OUT=path` writes the prompt
  to a file instead.

- [ ] **Step 1: Write the failing tests**: the prompt contains `RULES` verbatim; contains the
  home-nation convention (the `HOME_NATIONS` constant, worded from the Global Constraints); lists
  every country name in the database, one per line, in name order, plus `Unknown` and `Multiple`;
  names `get_admin_book` and `set_book_origin`; lists a book with two origins and a book with
  none, and not a book with one.

- [ ] **Step 2: Run, expect failures.** Run: `bin/rails test test/lib/services/books/origin/codex_prompt_test.rb`

- [ ] **Step 3: Implement.** The prompt's instructions, in this order:
  1. Work the books one at a time.
  2. Read the book and its current `origins` with `get_admin_book`.
  3. Research it on the web when the record does not settle it.
  4. Decide under the rules and the home-nation convention.
  5. Call `set_book_origin` exactly once, with a name copied from the allowed list.
  6. Never invent or respell a name. When no listed name fits, send `Unknown`.
  7. A 422 means the name is not on the list: pick again from the list. Do not retry it as sent.
  8. Keep a log line per book: id, title, the old and new origins, and one reason.

- [ ] **Step 4: Run** the test, then `bin/rails books:origin:codex_prompt | head -40` in dev to
  read the result.

- [ ] **Step 5: Commit** — `git commit -m "Add Codex origin prompt task"`

---

### Task 10: Documentation and production runbook

**Files:**
- Create: `docs/features/books-origin.md`
- Modify: `docs/manifest.yml` (new entry, sorted by path; `domains: [books]`, `kind: feature`)
- Modify: `docs/features/mcp-server.md` (the admin tool count and `set_book_origin` beside `set_book_cover`)
- Test: `web-app/test/lint/docs_manifest_test.rb`

- [ ] **Step 1: Write `docs/features/books-origin.md`**. It covers:
  - what origin is (one country of the book's literature; `RULES`; the home-nation convention; Unknown and Multiple)
  - origin vs setting vs original language
  - how the six collections read the labels and the exclude rule
  - the two YAML files and who reads each
  - the merger's one-origin rule
  - `set_book_origin`
  - the production runbook, in the spec's order: deploy → database snapshot → owner signs off `country_cleanup.yml` → `books:countries:cleanup` dry run, then `APPLY=1` → `books:origin:codex_prompt` → Codex batch → owner signs off `country_labels.yml` → `books:countries:labels` dry run, then `APPLY=1` → `CalculateWeights` and `CalculateRankingsJob` → Cloudflare purge. After the next weekly sync, re-run both dry runs (expect nothing to do) and the prompt task (expect no multi-origin books).

- [ ] **Step 2: Add the manifest entry, then run**
  `bin/rails test test/lint/docs_manifest_test.rb` — pass.

- [ ] **Step 3: Full verification.** Run `bin/rails test` and `bundle exec standardrb`. Expected:
  0 failures, 0 offenses, and no new warning lines.

- [ ] **Step 4: Rehearse in dev.** Take a snapshot first: `bin/snapshot-dev-db.sh --label pre-origin-cleanup`. Then:
  1. `bin/rails books:countries:cleanup`, then again with `APPLY=1`, then once more (expect no actions).
  2. `bin/rails books:countries:labels` (read the crossings), then `APPLY=1`.
  3. Rerun the earlier measurement: `/non-western` has no book with a western origin, and its top 50 contains none of *Hamlet*, *Jane Eyre*, *Frankenstein*, *The Hobbit*.

  Record the before and after counts in the doc's runbook section.

- [ ] **Step 5: Commit** — `git commit -m "Document book origin and the cleanup runbook"`
