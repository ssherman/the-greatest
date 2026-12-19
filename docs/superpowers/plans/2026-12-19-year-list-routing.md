# Year List Routing Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A books list's `covered_year` field decides its ranking (that year's ranking, never the main one). Year rankings exist for 1970 to the current year. Year rankings and year lists are shown publicly, with an explanation, but only when they have content.

**Architecture:** A nullable `lists.covered_year` column, with model validations and a `RankedList` guard against the main ranking. One placement service (`Services::Lists::PlaceByYear`) is called from every path that changes the field: the admin API update, the admin form, admin create, and the audit finish. A generalised year-creation service backs a one-off backfill task and a daily idempotent cron. The public side gets one "public year ranking" scope, used by new year pages, a year-end view of `/lists`, the book page, list pages, sitemaps, the public API and the `/rc/` gate.

**Tech Stack:** Rails 8, Minitest + fixtures + Mocha, ViewComponent, DaisyUI 5 / Tailwind 4, Sidekiq + sidekiq-cron, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-18-year-list-routing-design.md`. Read it first; this plan argues from it.

## Global Constraints

- Run Rails commands from `web-app/`. Tests: `bin/rails test`; lint: `bundle exec standardrb` (never `bin/rubocop`, never brakeman).
- Use generators: `bin/rails generate migration`, `bin/rails generate controller`, `bin/rails generate view_component:component`, `bin/rails generate sidekiq:job` (never `generate job`).
- Every migration and changed model ships with its annotaterb update in the same commit. `bin/rails db:migrate` runs it. Never set `ANNOTATERB_SKIP_ON_DB_TASKS`. The dev DB is shared: delete annotation lines for columns your `schema.rb` lacks.
- Never run destructive commands against the development DB. The backfill tasks in this plan only add rows and set NULL columns.
- Services use `Result = Struct.new(:success?, :data, :errors, keyword_init: true)` and live in `app/lib/services/`.
- Minitest 6: `assert_nil`, never `assert_equal nil`. Stub external work with Mocha. Controller tests assert behaviour (status, records), never copy or CSS.
- New and changed pages use `PageComponent` / `PageHeaderComponent` / `PanelComponent`, add no `container`, and use none of the removed daisyUI v4 classes.
- Turbo frames: none are planned. If one is added, links off-page need `target: "_top"`.
- Year range: **1970 to the current year**. Before 1970 there is no year ranking and `covered_year` stays blank.
- A **year ranking** is a `Books::RankingConfiguration` with `global: true`, `archived: false`, `primary: false`, and `year` set.
- A year ranking is **public** when it has at least one active list **and** at least one ranked book (`ranked_items.rank IS NOT NULL`).
- New years copy settings and penalties from the **latest existing year ranking** (2025 on production), falling back to the main ranking. The time-scope penalty rule is unchanged.
- One unarchived global year ranking per year, enforced **for books only** (music/games are left alone).
- Yearly awards (Booker, Pulitzer) never get `covered_year`. They stay on the main ranking with `yearly_award: true`.
- The generator's own output lists (`auto_generated_kind` `year_top` / `year_honorable_mention`) never get `covered_year`.
- Writing a year's rollup into the main ranking stays a manual act. Only the **year** ranking refreshes automatically, after a list is placed on it.
- Year pages and year lists' pages are **indexable**. `/rc/` pages stay noindex.

## Review Focus

1. **A list whose `covered_year` changes from one year to another** must end up only on the new year's ranking, not on both. Test in Task 2.
2. **A list on no ranking whose `covered_year` was never set** (a reader submission in the queue) must not be put on the main ranking by an unrelated field update. Placement runs only when `covered_year` changes. Test in Task 3.
3. **A year ranking whose list just went active, but whose refresh hasn't run yet** (no ranked books), must not appear on the public index, API, sitemap or `/rc/`. Test in Task 9.
4. **`covered_year` together with `yearly_award: true`**, whether sent in one update or with one already stored, is refused and nothing is written. Test in Task 1 (model) and Task 3 (service).
5. **A non-public year ranking reached through any `/rc/:id` route** (the book page `/rc/N/book/:slug` and the author page `/rc/N/author/:slug`, not only the ranking page `/rc/N`) returns 404. Test in Task 9.

---

### Task 1: Data model — `covered_year`, year-ranking lookup, guards

**Files:**
- Create: `web-app/db/migrate/<ts>_add_covered_year_to_lists.rb` (via `bin/rails generate migration AddCoveredYearToLists`)
- Modify: `web-app/app/models/list.rb`, `web-app/app/models/books/list.rb`, `web-app/app/models/ranked_list.rb`, `web-app/app/models/books/ranking_configuration.rb`
- Test: `web-app/test/models/list_test.rb`, `web-app/test/models/books/list_test.rb`, `web-app/test/models/ranked_list_test.rb`, `web-app/test/models/books/ranking_configuration_test.rb`

**Interfaces:**
- Produces:
  - Column `lists.covered_year :integer, null: true`, indexed.
  - Partial unique index `index_ranking_configurations_on_books_year` on `ranking_configurations (year)` `WHERE type = 'Books::RankingConfiguration' AND global AND NOT archived AND year IS NOT NULL`.
  - `RankingConfiguration.year_rankings` on the **base** class (scope: global, `archived: false`, `primary: false`, `year` not null; STI scopes it to the subclass it is called on). The shared "next year" action (Task 6) uses it for every domain.
  - `Books::RankingConfiguration.year_ranking_for(year) -> Books::RankingConfiguration | nil`.
  - `Books::RankingConfiguration.public_year_rankings` (scope: `year_rankings` that EXIST an active-list `ranked_list` AND EXIST a `ranked_item` with `rank IS NOT NULL`), ordered `year DESC`.
  - `Books::RankingConfiguration#year_ranking? -> Boolean`.

- [ ] **Step 1: Write the failing model tests**

`list_test.rb`:
- `test "covered_year and yearly_award cannot both be set"`: a books list with `covered_year: 2025, yearly_award: true` is invalid, and the error is on `:covered_year`.
- `test "covered_year must be an integer between 1900 and next year"`: 1899 and `Date.current.year + 2` are invalid; 1970 is valid when a year ranking exists (use fixture `books_year_2025` → 2025).

`books/list_test.rb`:
- `test "covered_year needs a year ranking for that year"`: `covered_year: 1971` with no 1971 ranking is invalid, and the message names the year. 2025 (fixture `books_year_2025`) is valid.
- `test "the year-ranking check only runs when covered_year changes"`: a list saved with 2025, after `books_year_2025` is archived via `update_column`, still saves an unrelated field change.

`ranked_list_test.rb`:
- `test "a list with covered_year cannot go on the main ranking"`: `RankedList.new(list: <books list with covered_year 2025>, ranking_configuration: ranking_configurations(:books_global))` is invalid. The same list on `books_year_2025` is valid.

`books/ranking_configuration_test.rb`:
- `year_ranking_for(2025)` returns `books_year_2025`; `year_ranking_for(2025)` returns nil once it is archived; `year_ranking_for(1999)` returns nil.
- `public_year_rankings` excludes a year ranking with no active list, and one with an active list but no ranked item with a rank. It includes one with both.
- A second unarchived global books ranking for 2025 raises `ActiveRecord::RecordNotUnique` on `save!(validate: false)`. An archived one, or a `Games::RankingConfiguration` with `year: 2025`, saves.

- [ ] **Step 2: Run them to verify they fail**

Run: `bin/rails test test/models/list_test.rb test/models/books/list_test.rb test/models/ranked_list_test.rb test/models/books/ranking_configuration_test.rb`
Expected: FAIL (unknown attribute `covered_year`, undefined methods).

- [ ] **Step 3: Write the migration and model changes**

- The migration adds the column, a plain index on `lists.covered_year`, and the partial unique index above. Use `algorithm: :concurrently` with `disable_ddl_transaction!` if other migrations in `db/migrate` do so for indexes on large tables. `lists` is small, so a plain index is fine otherwise.
- `List`: `validates :covered_year, numericality: {only_integer: true, in: 1900..(Date.current.year + 1)}, allow_nil: true`, and a validation that adds an error on `:covered_year` when it is present together with `yearly_award`.
- `Books::List`: `validate :covered_year_has_a_year_ranking, if: -> { covered_year.present? && will_save_change_to_covered_year? }`. Message: `"has no year ranking for <year>; year rankings exist for <min>–<max>"` (min/max from `year_rankings`).
- `RankedList`: `validate :covered_year_list_not_on_main_ranking`, which adds an error on `:list` when `ranking_configuration.default_primary?` and `list.covered_year.present?`.
- Scopes and methods as listed under Interfaces.

- [ ] **Step 4: Run migrate (annotaterb runs with it), then the tests**

Run: `bin/rails db:migrate && bin/rails test test/models/list_test.rb test/models/books/list_test.rb test/models/ranked_list_test.rb test/models/books/ranking_configuration_test.rb`
Expected: PASS. `git diff app/models test/fixtures` shows the annotation updates; remove lines for columns this branch's `schema.rb` lacks.

- [ ] **Step 5: Run the dynamic-lists tests that build same-year configurations**

Run: `bin/rails test test/lib/services/lists/generate_dynamic_lists_test.rb test/lib/actions/admin/create_next_year_configuration_test.rb`
Expected: tests that create a second **unarchived global books** ranking for an existing year now hit the unique index. Change them to build the competing configuration as `Games::RankingConfiguration` (the generator guard still exists for music/games), or to archive it, keeping each test's intent. Re-run until PASS.

- [ ] **Step 6: Commit**

```bash
git add web-app/db web-app/app/models web-app/test
git commit -m "Lists: covered_year, one books year ranking per year, guard the main ranking"
```

---

### Task 2: `Services::Lists::PlaceByYear`

**Files:**
- Create: `web-app/app/lib/services/lists/place_by_year.rb`
- Test: `web-app/test/lib/services/lists/place_by_year_test.rb`

**Interfaces:**
- Consumes: `year_ranking_for`, `year_rankings`, `RankingConfiguration.default_primary` (Task 1).
- Produces: `Services::Lists::PlaceByYear.call(list:, previous_year:) -> Result`. `data: {ranking_configuration_ids: [Integer] (rankings whose list set changed), year_ranking: Books::RankingConfiguration | nil}`. Callers invoke it only when `covered_year` changed, passing the old value. It runs inside the caller's transaction (`requires_new: true`). After commit, it requests a refresh of the year ranking when the list is active (see Step 3).

- [ ] **Step 1: Write the failing tests**

- `test "a covered_year moves the list off the main ranking onto its year ranking"`: list on `books_global` with `covered_year` 2025 → no `RankedList` on `books_global`, one on `books_year_2025`. `ranking_configuration_ids` contains both ids.
- `test "changing covered_year from one year to another leaves only the new year"` (Review Focus 1): create a 2024 year ranking, place the list on 2025, set 2024, call with `previous_year: 2025` → only the 2024 `RankedList` remains.
- `test "clearing covered_year puts the list back on the main ranking whatever its status"`: an unapproved list on `books_year_2025`, `covered_year` set to nil, `previous_year: 2025` → only a `books_global` `RankedList`.
- `test "it requests a refresh of the year ranking for an active list, after commit"`: `Services::RankingConfigurations::RequestRefresh.expects(:call).with(config: <year ranking>).once`. For an unapproved list, `RequestRefresh.expects(:call).never`.
- `test "it never refreshes the main ranking"`: `RequestRefresh.expects(:call).with(config: ranking_configurations(:books_global)).never`.
- `test "placing twice is a no-op"`: calling again leaves exactly one `RankedList` and returns an empty `ranking_configuration_ids`.

- [ ] **Step 2: Run to verify failure**

Run: `bin/rails test test/lib/services/lists/place_by_year_test.rb`
Expected: FAIL (uninitialized constant).

- [ ] **Step 3: Implement**

Destroy the list's `RankedList` rows on the main ranking and on every year ranking other than the target, then `find_or_create_by!` on the target (the year ranking, or the main ranking when `covered_year` is nil). Run the refresh request in an `ActiveRecord.after_all_transactions_commit` block so a rolled-back caller never enqueues one.

- [ ] **Step 4: Run to verify pass**

Run: `bin/rails test test/lib/services/lists/place_by_year_test.rb`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add web-app/app/lib/services/lists/place_by_year.rb web-app/test/lib/services/lists/place_by_year_test.rb
git commit -m "Lists: PlaceByYear moves a list to the ranking its covered_year names"
```

---

### Task 3: Wire placement into AdminUpdate, AdminCreate and the admin form

**Files:**
- Modify: `web-app/app/lib/services/lists/admin_update.rb`, `web-app/app/lib/services/lists/admin_create.rb`, `web-app/app/controllers/admin/books/lists_controller.rb`, `web-app/app/components/admin/lists/form_component.html.erb` (and `.rb` if the field is gated by list type there)
- Test: `web-app/test/lib/services/lists/admin_update_test.rb`, `web-app/test/lib/services/lists/admin_create_test.rb`, `web-app/test/controllers/admin/books/lists_controller_test.rb`

**Interfaces:**
- Consumes: `PlaceByYear.call(list:, previous_year:)` (Task 2).
- Produces:
  - `AdminUpdate::FIELDS` gains `covered_year`, placed directly after `num_years_covered`. `Audits::Snapshot::FIELDS` and `ListFullResource::FIELDS` share the constant, so audits and the admin resource pick it up.
  - `AdminUpdate.call` result `data` gains `ranking_configuration_ids:` (empty unless `covered_year` changed).
  - `AdminCreate.call(attrs:, ranking_configuration_id:, user:)`: `ranking_configuration_id` may be nil when `attrs["covered_year"]` is present.

- [ ] **Step 1: Write the failing tests**

`admin_update_test.rb`:
- Update the existing FIELDS test so it still passes with `covered_year` after `num_years_covered` (the last field stays `estimated_quality`).
- `test "setting covered_year places the list and reports the rankings touched"`: `PlaceByYear.expects(:call).with(list: @list, previous_year: nil).returns(<success>)`.
- `test "an update that leaves covered_year alone never places the list"` (Review Focus 2): a list on no ranking, update `number_of_voters` → `PlaceByYear.expects(:call).never`, and the list still has no `RankedList`.
- `test "covered_year with yearly_award true writes nothing"` (Review Focus 4): both in one call → failure, list unchanged. Also with `yearly_award` already true and only `covered_year` sent.
- `test "a covered_year with no year ranking is refused and writes nothing"`: 1971 → failure naming 1971; `@list.reload.covered_year` is nil.

`admin_create_test.rb`:
- `test "a list created with covered_year goes on that year's ranking"`: `ranking_configuration_id: nil`, `covered_year: 2025` → `RankedList` on `books_year_2025` only.
- `test "covered_year with a ranking_configuration_id naming another ranking is refused"`: `books_global.id` with 2025 → failure whose message names `books_year_2025.id`, and no list is created.

`admin/books/lists_controller_test.rb`:
- `test "updating covered_year in the admin form moves the list"`: PATCH with `covered_year: 2025` → redirect, list on `books_year_2025`, not on `books_global`.
- `test "the admin form refuses a covered_year with no year ranking"`: 1971 → 422.

- [ ] **Step 2: Run to verify failure**

Run: `bin/rails test test/lib/services/lists/admin_update_test.rb test/lib/services/lists/admin_create_test.rb test/controllers/admin/books/lists_controller_test.rb`
Expected: FAIL.

- [ ] **Step 3: Implement**

- `AdminUpdate`: wrap `save` and placement in `::List.transaction`. Call `PlaceByYear` only when `list.saved_change_to_covered_year?`. If placement fails, roll back and return its errors.
- `AdminCreate`: when `covered_year` is present, the target is `year_ranking_for(covered_year)`. Refuse a non-nil `ranking_configuration_id` that differs from it, with `"lists covering <year> go on <name> (id <id>); leave ranking_configuration_id out"`. Create the `RankedList` on the target. Validation failures (no year ranking) surface through `list.save`.
- Admin form: `Admin::Books::ListsController` overrides `permitted_params` to add `:covered_year`, and overrides `update` and `create` to save and place in one transaction (same rule: place only on change). The form shows a "Covers year" number field for books lists only, next to `year_published`, with hint text: "Best-of lists for one calendar year (1970 on). Leave blank for all-time lists and awards."

- [ ] **Step 4: Run to verify pass**

Same command. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add web-app/app web-app/test
git commit -m "Lists: covered_year is editable in the admin API and form, and places the list"
```

---

### Task 4: Audit finish routes by `covered_year`

**Files:**
- Modify: `web-app/app/lib/services/lists/audits/finish.rb`
- Test: `web-app/test/lib/services/lists/audits/finish_test.rb`

**Interfaces:**
- Consumes: `year_ranking_for`, `PlaceByYear` (Tasks 1–2).
- Produces: a finish result `data[:ranking_configuration_id]` naming the year ranking for a list with `covered_year`.

- [ ] **Step 1: Write the failing tests**

- `test "a claimed list with covered_year activates onto its year ranking without a ranking id"`: intake list, `covered_year` 2025, verified finish with every row in place → active, on `books_year_2025`, not on `books_global`, and `data[:ranking_configuration_id] == books_year_2025.id`.
- `test "a ranking id that disagrees with covered_year is refused"`: pass `books_global.id` → failure naming `books_year_2025`, nothing changed, the list stays held.
- `test "a ranking id naming a year ranking for a list without covered_year is refused"`: message tells the agent to set `covered_year` instead.
- `test "activation onto a year ranking requests that year's refresh"`: `RequestRefresh.expects(:call).with(config: ranking_configurations(:books_year_2025)).once`. This also covers an `AdminCreate` list (`activate_after_audit`) with `covered_year`.
- The existing tests for lists without `covered_year` stay green.

- [ ] **Step 2: Run to verify failure**

Run: `bin/rails test test/lib/services/lists/audits/finish_test.rb`
Expected: FAIL.

- [ ] **Step 3: Implement**

Resolve `@ranking` from `covered_year` before the existing `ranking_configuration_id` handling, with the two refusals above. On activation of a list with `covered_year`, request the year ranking's refresh after commit (reuse `PlaceByYear`'s after-commit pattern, or call `RequestRefresh` in `ActiveRecord.after_all_transactions_commit`).

- [ ] **Step 4: Run to verify pass**

Same command. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add web-app/app/lib/services/lists/audits/finish.rb web-app/test/lib/services/lists/audits/finish_test.rb
git commit -m "List audits: finishing routes a list by covered_year"
```

---

### Task 5: Admin API and MCP — `covered_year` in, out and as a filter

**Files:**
- Modify: `web-app/app/controllers/api/v1/admin/books/lists_controller.rb`, `web-app/app/controllers/api/v1/admin/books/list_audits_controller.rb` (description only, if it documents routing), `web-app/app/lib/api/v1/admin/books/list_resource.rb`, `web-app/config/api/v1/admin_openapi.yaml`
- Test: `web-app/test/controllers/api/v1/admin/books/lists_controller_test.rb`, plus whatever OpenAPI/MCP catalogue conformance tests exist (`grep -rl admin_openapi web-app/test`)

**Interfaces:**
- Consumes: Tasks 3–4.
- Produces: tool arguments `covered_year` on `update_admin_list` and `create_admin_list` (integer or null, clearable); `ranking_configuration_id` optional on `create_admin_list` when `covered_year` is given; `covered_year` on `get_admin_list` and on `search_admin_lists` rows; a `covered_year` query filter on `search_admin_lists`.

- [ ] **Step 1: Write the failing request tests**

- PATCH `covered_year: 2025` → 200, the body's `covered_year` is 2025, and `rankings` lists `books_year_2025` only.
- PATCH `covered_year: null` → 200; the list is on `books_global`.
- POST with `covered_year: 2025` and no `ranking_configuration_id` → 201.
- POST with neither → 400 (`ranking_configuration_id must be an integer`).
- GET index `?covered_year=2025` returns only lists with that value.

- [ ] **Step 2: Run to verify failure**

Run: `bin/rails test test/controllers/api/v1/admin/books/lists_controller_test.rb`
Expected: FAIL.

- [ ] **Step 3: Implement**

Add `"covered_year" => :year` to `FIELDS` and to `CLEARABLE`. Make `ranking_configuration_id` optional when `covered_year` is present. Add the index filter. Update the OpenAPI schemas: the create/update bodies, the full list and list-row schemas, the search parameter, and the `update_admin_list` / `create_admin_list` / `finish_list_audit` descriptions. Say that `covered_year` decides the ranking, that `finish_list_audit` needs no `ranking_configuration_id` for such a list, and that a mismatch is refused.

- [ ] **Step 4: Run to verify pass, including the catalogue tests**

Run: `bin/rails test test/controllers/api/v1/admin test/lib/mcp`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add web-app/app/controllers/api web-app/app/lib/api web-app/config/api web-app/test
git commit -m "Admin API: covered_year on list create, update, read and search"
```

---

### Task 6: Create year rankings — service, backfill task, daily cron

**Files:**
- Create: `web-app/app/lib/services/ranking_configurations/create_year.rb`, `web-app/app/sidekiq/books/ensure_current_year_ranking_job.rb` (via `bin/rails generate sidekiq:job books/ensure_current_year_ranking`)
- Modify: `web-app/app/lib/actions/admin/create_next_year_configuration.rb`, `web-app/lib/tasks/dynamic_lists.rake`, `web-app/config/schedule.yml`
- Test: `web-app/test/lib/services/ranking_configurations/create_year_test.rb`, `web-app/test/lib/actions/admin/create_next_year_configuration_test.rb`, `web-app/test/sidekiq/books/ensure_current_year_ranking_job_test.rb`, `web-app/test/lib/tasks/dynamic_lists_rake_test.rb` (create if no rake test convention exists; follow any existing `test/lib/tasks` pattern)

**Interfaces:**
- Produces:
  - `Services::RankingConfigurations::CreateYear.call(config_class:, year:) -> Result`, with `data: {ranking_configuration:, created: Boolean, copied:, added:, skipped:}`. Idempotent: an existing unarchived global ranking for that year returns `created: false`.
  - Rake `dynamic_lists:backfill_years`: sets `year` on global, non-primary books rankings whose `year` is nil and whose name matches `/\bof (\d{4})\b/`, and prints each change and each skip.
  - Rake `dynamic_lists:create_years[from,to]` (defaults 1970 and the current year): runs `backfill_years` first, then `CreateYear` for each missing year, newest first, and prints a summary.
  - `Books::EnsureCurrentYearRankingJob#perform`: `CreateYear.call(config_class: Books::RankingConfiguration, year: Date.current.year)`. Scheduled daily (`"30 5 * * *"`) so a missed January 1 run recovers. Creating an empty ranking does not touch the main ranking.

- [ ] **Step 1: Write the failing tests**

- `create_year_test.rb`:
  - Creating 1999 copies exponent and bonus pool from the latest year ranking (`books_year_2025`), not from `books_global`.
  - Penalties: everything from the source, plus the main ranking's missing ones, minus the `list_time_scope` category and the `num_years_covered` dynamic type.
  - `apply_list_dates_penalty` is false.
  - Name `"The Best Books of 1999"`, `year` 1999, `published_at` nil.
  - Calling twice returns `created: false` and makes no second row.
  - With no year ranking at all, it copies from the main ranking.
- `create_next_year_configuration_test.rb`: the action still creates latest + 1 and delegates to `CreateYear` (existing assertions stay).
- The job test: the job creates the current year's ranking, and a second run creates nothing.
- The rake test: `backfill_years` sets 2024 on a fixture ranking named "The Best Books of 2024" with `year` nil, and skips "Weird name". `create_years[2023,2025]` with 2025 existing creates 2023 and 2024 only.

- [ ] **Step 2: Run to verify failure**

Run: `bin/rails test test/lib/services/ranking_configurations/create_year_test.rb test/lib/actions/admin/create_next_year_configuration_test.rb test/sidekiq/books test/lib/tasks`
Expected: FAIL.

- [ ] **Step 3: Implement**

Move `build_configuration`, `applicable_values`, `excluded?` and the transaction from the action into `CreateYear`. The source is `config_class.year_rankings.order(year: :desc).first || config_class.default_primary`. `year_rankings` is on the base class (Task 1), so the action stays generic across domains. Keep the action's success message and data keys.

- [ ] **Step 4: Run to verify pass**

Same command. Expected: PASS.

- [ ] **Step 5: Run it on development**

The dev DB is a production restore, so this exercises the real rows. It only adds rankings and sets NULL `year` columns.

Run: `bin/rails dynamic_lists:create_years`
Expected: 5 → 2024, 6 → 2023, 7 → 2025 backfilled, then 54 rankings created (1970–2022 and 2026). A second run creates 0.

- [ ] **Step 6: Commit**

```bash
git add web-app/app web-app/lib/tasks web-app/config/schedule.yml web-app/test
git commit -m "Year rankings: create any year, backfill 1970 on, keep the current year present"
```

---

### Task 7: Empty year rankings are harmless

**Files:**
- Modify: `web-app/app/lib/services/lists/generate_dynamic_lists.rb`, `web-app/app/sidekiq/generate_dynamic_lists_job.rb`, `web-app/app/lib/actions/admin/generate_dynamic_lists.rb` (message only)
- Test: `web-app/test/lib/services/lists/generate_dynamic_lists_test.rb`, `web-app/test/sidekiq/generate_dynamic_lists_job_test.rb`, `web-app/test/lib/item_rankings/calculator_test.rb` (or the existing calculator test file), `web-app/test/lib/rankings/bulk_weight_calculator_test.rb` (or existing)

**Interfaces:**
- Produces: `GenerateDynamicLists` result `data[:skipped] == true` (with `source_list_count: 0` and no list keys) when the year has no active source lists and owns no output lists yet.

- [ ] **Step 1: Write the failing tests**

- `calculate_rankings` on a fresh year ranking with no `ranked_lists` succeeds, and the ranking has 0 `ranked_items`. `BulkWeightCalculator.new(config).call` returns no errors.
- `test "a year with no active lists creates no output lists"`: success, `data[:skipped]`, and no `Books::List` with `auto_generated_year` for that year.
- `test "a year that already owns output lists empties them when its lists are gone"`: today's behaviour, now pinned.
- `test "generated output lists never carry covered_year"`: after a normal run, both output lists have nil `covered_year`, including when one was hand-set to a year before the run.
- Job: a skipped result logs and does not raise.

- [ ] **Step 2: Run to verify failure**

Run: `bin/rails test test/lib/services/lists/generate_dynamic_lists_test.rb test/sidekiq/generate_dynamic_lists_job_test.rb`
Expected: FAIL on the skip and `covered_year` tests (the calculator tests may already pass; keep them as pins).

- [ ] **Step 3: Implement**

After `refresh_year_rankings`, return the skipped result when `source_list_count.zero?` and neither generated list exists for `(kind, year)`. Add `covered_year: nil` to `assert_fields`. The job's log line handles the skipped shape.

- [ ] **Step 4: Run to verify pass**

Same command, plus the calculator tests. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add web-app/app web-app/test
git commit -m "Year rollups: an empty year generates nothing"
```

---

### Task 8: Agent prompts decide `covered_year`, not a ranking

**Files:**
- Create: `web-app/config/mcp/books/prompts/_list_covered_year_rule.md.erb`
- Modify: `web-app/config/mcp/books/prompts/unapproved_lists.md.erb`, `new_lists.md.erb`, `list_audit.md.erb`, `_list_year_ranking_rules.md.erb`, `_list_research_rules.md.erb`, `web-app/app/lib/services/agent_prompts.rb`
- Test: `web-app/test/lib/services/agent_prompts_test.rb`

**Interfaces:**
- Consumes: `Books::RankingConfiguration.year_rankings` (for the year range shown in the rule).
- Produces: a `covered_year_rule` local rendered into all three prompts; `ranking_table` shows only global, unarchived rankings with `year: nil`.

- [ ] **Step 1: Write the failing prompt tests**

- All three prompts include the covered-year rule text and the current range (`"1970"` and `Date.current.year.to_s` when those rankings exist; build two in the test).
- `for_unapproved_lists` no longer lists `books_year_2025` in its ranking table, and still lists `books_global`.
- `for_new_lists(ranking_configuration: books_year_2025)` tells the agent to send `covered_year` 2025 on create.
- The research rules no longer call a yearly best-of list a `yearly_award`.

- [ ] **Step 2: Run to verify failure**

Run: `bin/rails test test/lib/services/agent_prompts_test.rb`
Expected: FAIL.

- [ ] **Step 3: Write the prompt changes**

- `_list_covered_year_rule`: set `covered_year` for a best-of or favourites list of one calendar year from <min> to <max>. Leave it blank for all-time and multi-year lists, for recurring awards (those keep `yearly_award: true` and go on the main ranking), and for years before <min>. `covered_year` decides the ranking: setting it moves the list to that year's ranking; never pass `ranking_configuration_id` for such a list.
- `unapproved_lists.md.erb` step 6 becomes "Decide `covered_year` first" (render the rule). Step 9 says `ranking_configuration_id` is not needed when `covered_year` is set. The year-rules header becomes "When the list has a `covered_year`". The closing report names each list's `covered_year`, and the reminder lists the years touched so they can be regenerated.
- `new_lists.md.erb`: on a year ranking, step 3 sends `covered_year: <year>`. Otherwise it renders the rule.
- `list_audit.md.erb`: render the rule.
- `_list_research_rules.md.erb`: `yearly_award` is true for a recurring award, and a one-year best-of list is not an award (set `covered_year`, leave `yearly_award` false). Add `covered_year` to the `update_admin_list` field list.

- [ ] **Step 4: Run to verify pass**

Same command. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add web-app/config/mcp web-app/app/lib/services/agent_prompts.rb web-app/test/lib/services/agent_prompts_test.rb
git commit -m "Agent prompts: decide covered_year; the server picks the ranking"
```

---

### Task 9: Only year rankings with content are visible (`/rc/`, public API)

**Files:**
- Create: `web-app/app/lib/books/ranking_configuration_counts.rb`
- Modify: `web-app/app/controllers/concerns/ranking_configuration_gating.rb`, `web-app/app/controllers/api/v1/books/base_controller.rb` (`addressable_configurations`), `web-app/app/controllers/api/v1/books/ranking_configurations_controller.rb`
- Test: `web-app/test/controllers/books/ranked_items_controller_test.rb`, `web-app/test/controllers/books/books_controller_test.rb`, `web-app/test/controllers/books/lists_controller_test.rb`, `web-app/test/controllers/api/v1/books/ranking_configurations_controller_test.rb`, `web-app/test/lib/books/ranking_configuration_counts_test.rb`

**Interfaces:**
- Consumes: `public_year_rankings`, `year_ranking?` (Task 1).
- Produces: `Books::RankingConfigurationCounts.call(ids) -> {id => {item_count: Integer, list_count: Integer}}`, moved from `RankingConfigurationsController#counts_for` with no behaviour change. Task 10 uses it.

- [ ] **Step 1: Write the failing tests**

- `/rc/<empty year id>` → 404, `/rc/<empty year id>/book/<slug>` → 404, `/rc/<empty year id>/author/<slug>` → 404 (Review Focus 5). A public year ranking (give `books_year_2025` an active list and a ranked item in setup) → 200 on the same three.
- A year ranking with an active list but no ranked items → 404 (Review Focus 3).
- API `GET /api/v1/ranking_configurations` omits empty and not-yet-ranked year rankings. Show for one → 404. The primary ranking and member rankings are unaffected.
- The counts test pins the moved method's output.

- [ ] **Step 2: Run to verify failure**

Run: `bin/rails test test/controllers/books test/controllers/api/v1/books test/lib/books/ranking_configuration_counts_test.rb`
Expected: FAIL.

- [ ] **Step 3: Implement**

`gate_ranking_configuration!` raises `RecordNotFound` for a global config that is a `Books::RankingConfiguration` year ranking not in `public_year_rankings`. Every public finder already calls the gate. `addressable_configurations` excludes year rankings not in `public_year_rankings`.

- [ ] **Step 4: Run to verify pass**

Same command. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add web-app/app web-app/test
git commit -m "Year rankings: hidden from /rc/ and the public API until they have lists and books"
```

---

### Task 10: Public year pages, the explanation, and their links

**Files:**
- Create: `web-app/app/controllers/books/year_rankings_controller.rb` and views `index.html.erb`, `show.html.erb` (via `bin/rails generate controller books/year_rankings index show --skip-routes`); `web-app/app/components/books/year_lists_explainer_component.rb` + `.html.erb` (via `bin/rails generate view_component:component books/year_lists_explainer`); `web-app/app/lib/sitemaps/books/year_rankings.rb`
- Modify: `web-app/config/routes.rb` (books block, near `rankings/archive`), `web-app/app/views/books/ranked_items/index.html.erb` (footer link), `web-app/app/views/books/ranking_archives/index.html.erb` (link), `web-app/app/components/rankings/page_component.html.erb` (books-only "Year-end lists" section, `id="year-end-lists"`), `web-app/app/lib/sitemaps/registry.rb`, `web-app/app/lib/sitemaps/static_pages.rb`
- Test: `web-app/test/controllers/books/year_rankings_controller_test.rb`, `web-app/test/components/books/year_lists_explainer_component_test.rb`, `web-app/test/lib/sitemaps/books/year_rankings_test.rb`

**Interfaces:**
- Consumes: `public_year_rankings`, `Books::RankingConfigurationCounts` (Tasks 1, 9), `Books::RankedBooksQuery`.
- Produces:
  - Routes: `books_year_rankings` → `GET /rankings/years`; `books_year_ranking` → `GET /rankings/years/:year` (`year: /\d{4}/`); `books_year_ranking_page` → `/rankings/years/:year/page/:page`. HTML only, like the archive routes.
  - `Books::YearListsExplainerComponent.new(variant: :full | :short, year_ranking: nil)`. `:short` is one paragraph linking to `/rankings#year-end-lists`. When `year_ranking` is given, it names the year and links to that year's page. Copy is fixed here: "Year-end lists cover the books of a single year, like "The Best Books of <year>". We rank each year's lists together in The Best Books of <year>. That combined ranking then counts toward the main ranking as one list, so a busy year can't crowd out the classics." (Without a year, use 2024 in the example.)

- [ ] **Step 1: Write the failing tests**

- Index → 200, and it renders only public year rankings (assert the `href`s of year links present/absent: the public one yes, an empty one no).
- Show for a public year → 200, `@indexable` true, canonical path `/rankings/years/2025`. Show for an empty year → 404. Show for 1965 → 404.
- Pagination route `/rankings/years/2025/page/2` → 200 when there are more than 100 ranked books, otherwise Pagy's normal out-of-range behaviour.
- Component: `:short` renders a link to `/rankings#year-end-lists`; with `year_ranking: books_year_2025` it links to `/rankings/years/2025`.
- Sitemap: entries are `/rankings/years/<year>` for public years only. `/rankings/years` is in the static pages.

- [ ] **Step 2: Run to verify failure**

Run: `bin/rails test test/controllers/books/year_rankings_controller_test.rb test/components/books/year_lists_explainer_component_test.rb test/lib/sitemaps`
Expected: FAIL.

- [ ] **Step 3: Implement**

- Controller: layout `books/application`, `ads_eligible only: [:index, :show]`, `Cacheable` (`cache_for_index_page` / `cache_for_show_page`), `PathBasedPagination`.
- Index: `public_year_rankings` plus counts.
- Show: find in `public_year_rankings` by `year` or 404. Use `pagy_path(Books::RankedBooksQuery.call(ranking_configuration: <year ranking>, categories: [], countries: [], year_start: nil, year_end: nil, collection: nil), limit: 100)`, plus the year's active lists via `ranked_lists.with_active_list.includes(:list).order(weight: :desc NULLS LAST)` for "Built from these lists".
- Book cards get `ranking_configuration: Books::RankingConfiguration.default_primary` so book links stay canonical, not `/rc/`.
- Views: `PageComponent` (`:wide` for show, `:narrow` for index) and `PageHeaderComponent`. The index rows follow the Past rankings markup. The explainer is at the top of both pages. Show has the line "Ranked from N year-end lists". No filter bar.
- The footer link "Best books by year" goes next to "Past rankings" on the main ranking (only on the non-`/rc/` page, like Past rankings) and on the Past rankings page.
- The `/rankings` section uses the full explainer, rendered for `domain: :books` only.

- [ ] **Step 4: Run to verify pass**

Same command. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add web-app/app web-app/config/routes.rb web-app/test
git commit -m "Books: public year rankings index and year pages, with the year-end explainer"
```

---

### Task 11: Year lists on `/lists`, list pages, book pages and the list sitemap

**Files:**
- Create: `web-app/app/lib/books/year_lists_query.rb`; `web-app/app/components/books/year_list_appearances_component.rb` + `.html.erb` (via the component generator); `web-app/app/views/books/lists/year_end.html.erb`
- Modify: `web-app/config/routes.rb`, `web-app/app/controllers/books/lists_controller.rb`, `web-app/app/views/books/lists/index.html.erb` (view switch), `web-app/app/views/books/lists/show.html.erb`, `web-app/app/lib/books/book_listings_query.rb`, `web-app/app/controllers/books/books_controller.rb`, `web-app/app/views/books/books/show.html.erb`, `web-app/app/lib/sitemaps/ranked_lists.rb`, `web-app/app/lib/sitemaps/registry.rb`
- Test: `web-app/test/lib/books/year_lists_query_test.rb`, `web-app/test/lib/books/book_listings_query_test.rb`, `web-app/test/controllers/books/lists_controller_test.rb`, `web-app/test/controllers/books/books_controller_test.rb`, `web-app/test/components/books/year_list_appearances_component_test.rb`, `web-app/test/lib/sitemaps/ranked_lists_test.rb`

**Interfaces:**
- Consumes: `public_year_rankings`, `Books::YearListsExplainerComponent` (Tasks 1, 10).
- Produces:
  - `Books::YearListsQuery.call(query: nil) -> ActiveRecord::Relation<RankedList>`: rows on public year rankings with active books lists, `includes(:list, :ranking_configuration)`, ordered `ranking_configurations.year DESC, ranked_lists.weight DESC NULLS LAST, lists.id ASC`. `query` filters with `List.search_text`.
  - `Books::BookListingsQuery.year_listings(book:) -> Array<ListItem>`: each row carries `year` and `weight` attributes, from public year rankings only, same ordering as above.
  - Route `books_year_end_lists` → `GET /lists/year-end`, with `/lists/year-end/page/:page`. Declared before any `lists/:id` route; `:id` is constrained to digits.
  - `Books::YearListAppearancesComponent.new(listings:, item_counts:)`: groups by `year`. Each group is headed "N year-end lists for <year>" and links to `/rankings/years/<year>`. It has the `:short` explainer and uses a native `<details>` past 25 rows, like `ListAppearancesComponent`.
  - `Sitemaps::RankedLists.new(..., include_public_years: false)`; books passes `true`.

- [ ] **Step 1: Write the failing tests**

- `YearListsQuery`: returns a list on public `books_year_2025`. Excludes a list on an empty year ranking, an unapproved list, and lists on the main ranking. Orders 2025 before 2024.
- `/lists/year-end` → 200 and `@indexable` (no query). With `?q=` → `@indexable` false, not cached. `/lists` still returns only main-ranking lists.
- `/lists/<year list id>` → 200 and `@indexable` true, and `@ranked_list` is the year ranking's row. A list on no ranking stays non-indexable.
- Book page: `@year_listings` holds the year list's item, and `@listings` (main) does not.
- `year_listings` excludes lists on non-public year rankings.
- Component: renders a group heading link to `/rankings/years/2025`, and renders nothing for an empty array.
- Sitemap: the books lists sitemap includes the public year ranking's active list; the games lists sitemap is unchanged.

- [ ] **Step 2: Run to verify failure**

Run: `bin/rails test test/lib/books test/controllers/books/lists_controller_test.rb test/controllers/books/books_controller_test.rb test/components/books test/lib/sitemaps`
Expected: FAIL.

- [ ] **Step 3: Implement**

- `Books::ListsController#year_end`: same caching and pagination (`limit: 50`) as `index`. Renders a join of two tabs, "All-time lists" (`/lists`) and "Year-end lists" (`/lists/year-end`), on both views. The full explainer is at the top of the year-end view. Groups render by `ranked_list.ranking_configuration.year`, with each heading linking to the year page. Cards use `Lists::CardComponent` with the year ranking's `ranked_list`.
- `show`: `@ranked_list = main row || year-ranking row (when the list's covered_year ranking is public)`. `@year_ranking` is set for the latter, and the view renders the `:short` explainer with it above the weight breakdown. Check every place `show.html.erb` and `Lists::WeightBreakdownComponent` read `@ranked_list` or name "the main ranking", so the year case reads correctly.
- Book page: `@year_listings` and the new component directly below `Books::ListAppearancesComponent`. Item counts come from `BookListingsQuery.item_counts`.

- [ ] **Step 4: Run to verify pass**

Same command. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add web-app/app web-app/config/routes.rb web-app/test
git commit -m "Books: year-end lists on /lists, list pages, book pages and the sitemap"
```

---

### Task 12: Clean-up tasks — backfill and candidate report

**Files:**
- Create: `web-app/lib/tasks/lists/year_lists.rake`, `web-app/app/lib/services/lists/year_list_candidates.rb`
- Test: `web-app/test/lib/services/lists/year_list_candidates_test.rb`, a rake test for the backfill (follow the Task 6 rake-test pattern)

**Interfaces:**
- Produces:
  - Rake `lists:backfill_covered_year`: for each list on a year ranking with nil `covered_year`, sets it to the ranking's `year` via `update!`. That is not a placement: the list is already there. It skips and prints lists with `yearly_award: true` or also on the main ranking. Idempotent. Prints counts.
  - `Services::Lists::YearListCandidates.call -> Array<Hash>`: books lists, not rejected, not auto-generated, `covered_year` nil, on the main ranking or on no ranking, whose name contains exactly one 4-digit year from 1970 to the current year. Keys: `id, name, status, year_published, yearly_award, num_years_covered, ranking_ids, name_year`.
  - Rake `lists:year_candidates[path]`: writes the candidates as CSV to `path` (default `tmp/year-list-candidates-<date>.csv`) and prints the path and count.

- [ ] **Step 1: Write the failing tests**

- Backfill sets 2025 on a list on `books_year_2025`. It skips one with `yearly_award` true. A second run changes nothing.
- Candidates: includes "100 Notable Books of 2022" on no ranking and "Best of 2019" on `books_global`. Excludes "Booker 2001–2025" (two years), an auto-generated year list, a rejected list, and a list that already has `covered_year`.

- [ ] **Step 2: Run to verify failure**

Run: `bin/rails test test/lib/services/lists/year_list_candidates_test.rb test/lib/tasks`
Expected: FAIL.

- [ ] **Step 3: Implement** as described under Interfaces.

- [ ] **Step 4: Run to verify pass**

Same command. Expected: PASS.

- [ ] **Step 5: Run the backfill on development**

Run: `bin/rails lists:backfill_covered_year && bin/rails lists:year_candidates`
Expected: about 130 lists backfilled on 2023–2025 (dev counts may differ from production), and a CSV path printed. Note both counts for the PR.

- [ ] **Step 6: Commit**

```bash
git add web-app/lib/tasks/lists/year_lists.rake web-app/app/lib/services/lists/year_list_candidates.rb web-app/test
git commit -m "Lists: backfill covered_year and report single-year lists still on the main ranking"
```

---

### Task 13: E2E, docs, full verification

**Files:**
- Create: `web-app/e2e/tests/books/year-rankings.spec.ts`, `docs/features/year-rankings.md`
- Modify: `web-app/e2e/tests/books/lists.spec.ts` (year-end view), `docs/features/list-audits.md`, `docs/manifest.yml`

- [ ] **Step 1: Write the E2E spec**

On dev data after Tasks 6 and 12 ran:
- `/rankings/years` shows "The Best Books of 2025" and links to `/rankings/years/2025`. That page shows book cards and a "Built from these lists" section whose first link opens a list page.
- `/lists/year-end` shows a 2025 group heading.
- A book page for a book on a 2025 list shows the year-end group.
- `/rankings/years/1965` is a 404.

Target by role and text; add a `data-testid` only where neither works.

- [ ] **Step 2: Confirm port 3000 is this worktree's, build, serve, run**

```bash
pid=$(ss -ltnpH 'sport = :3000' | grep -oP 'pid=\K[0-9]+' | head -1)
[ -n "$pid" ] && readlink /proc/$pid/cwd || echo "port 3000 is free"
```
If another checkout holds the port, stop and tell Shane; do not kill it. Otherwise run `yarn build:all`, `bin/rails server` (background), then `yarn test:e2e e2e/tests/books/year-rankings.spec.ts e2e/tests/books/lists.spec.ts`.
Expected: PASS.

- [ ] **Step 3: Docs**

- `docs/features/year-rankings.md`: what `covered_year` means; the placement rule and its callers; year creation (`dynamic_lists:create_years`, the daily job); the public-visibility rule; the public pages; the clean-up tasks; the production rollout order from the spec.
- `docs/features/list-audits.md`: routing is by `covered_year`.
- `docs/manifest.yml`: add the new entry (`domains: [books]`, `kind: feature`) and refresh the list-audits summary.

- [ ] **Step 4: Full verification**

Run: `bin/rails test && bin/rails test:system && bundle exec standardrb && CI=1 bin/rails zeitwerk:check`
Expected: 0 failures, 0 errors, no new warning lines, standardrb clean, zeitwerk OK.

- [ ] **Step 5: Commit**

```bash
git add web-app/e2e docs
git commit -m "Year rankings: E2E, feature doc, manifest"
```
