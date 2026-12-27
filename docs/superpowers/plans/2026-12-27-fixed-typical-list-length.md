# Fixed Typical List Length Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let a ranking name a fixed typical list length, so adding short lists cannot change the position bonus on existing lists.

**Architecture:** One nullable column on `ranking_configurations`. One reader, `RankingConfiguration#list_length_rule`, returns the fixed number or today's median, and both the calculator and the public page use it. Everything else follows the path `voter_count_full_credit` already takes.

**Tech Stack:** Rails 8, Minitest + fixtures + Mocha, ViewComponent, daisyUI 5, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-27-fixed-typical-list-length-design.md`

## Global Constraints

- Column: `typical_list_length`, integer, nullable, no default. Valid values: blank, or an integer from 2 to 10,000.
- Blank must give exactly today's scores. Nothing changes at deploy, on any site.
- Do not change the gem, list weights, `List.median_list_count`, or any existing ranking's data.
- Run Rails and yarn from `web-app/`. Let `db:migrate` run annotaterb; never set `ANNOTATERB_SKIP_ON_DB_TASKS`. The dev database is shared, so drop annotation lines for columns this branch's `schema.rb` lacks.
- Lint with `bundle exec standardrb`. No brakeman.
- Controller tests assert behavior, never copy. Component tests may assert the copy given here.

## Review Focus

1. A blank form field must save as nil (median), not 0. Tests in Task 2.
2. A site with no lists has a median of 0; the reader and page must not raise. Tests in Tasks 1 and 3.
3. A median can be fractional (99.5) or a whole float (22.0); the page must show "99.5" and "22". Test in Task 1.
4. Music shows two rankings side by side; one may be fixed while the other is not. Test in Task 3.
5. A member's ranking that is blank must stay on the median when the official one is fixed. Test in Task 1.

---

### Task 1: The setting and the rule

**Files:**
- Create: migration `AddTypicalListLengthToRankingConfigurations` (use `bin/rails generate migration`)
- Modify: `app/models/ranking_configuration.rb`, `app/lib/item_rankings/calculator.rb`, `app/lib/services/ranking_configurations/create_year.rb`
- Test: `test/models/ranking_configuration_test.rb`, `test/lib/item_rankings/books/calculator_test.rb`, `test/lib/services/ranking_configurations/create_year_test.rb`

**Interfaces:**
- Produces: `RankingConfiguration::ListLengthRule = Data.define(:fixed, :length)` with `#fixed?`
- Produces: `RankingConfiguration#list_length_rule -> ListLengthRule`. Fixed: the column. Otherwise `List.median_list_count(type: type.sub("RankingConfiguration", "List"))`, returned as an Integer when it is whole.

- [ ] **Step 1: Generate the migration, run `bin/rails db:migrate`, and check the annotation diff holds only the new column.**

- [ ] **Step 2: Write the failing model tests**

```ruby
test "typical_list_length is optional and must be an integer from 2 to 10,000" do
  config = ranking_configurations(:books_global)
  [nil, 2, 35, 10_000].each { |v|
    config.typical_list_length = v
    assert config.valid?, "#{v.inspect} should be valid"
  }
  [1, 0, -5, 10_001, 2.5].each { |v|
    config.typical_list_length = v
    assert_not config.valid?, "#{v.inspect} should be invalid"
  }
end

test "list_length_rule uses the fixed number without querying the median" do
  config = ranking_configurations(:books_global)
  config.typical_list_length = 35
  List.expects(:median_list_count).never
  rule = config.list_length_rule
  assert rule.fixed?
  assert_equal 35, rule.length
end

test "list_length_rule falls back to the median of its own list type" do
  config = ranking_configurations(:music_albums_global)
  {22.0 => "22", 99.5 => "99.5", 0 => "0"}.each do |median, shown|
    List.expects(:median_list_count).with(type: "Music::Albums::List").returns(median)
    rule = config.list_length_rule
    assert_not rule.fixed?
    assert_equal shown, rule.length.to_s
  end
end

test "a member's blank ranking stays on the median when the official one is fixed" do
  Books::RankingConfiguration.default_primary.update_columns(typical_list_length: 35)
  assert_not Books::RankingConfiguration.new(global: false).list_length_rule.fixed?
end
```

- [ ] **Step 3: Write the failing calculator tests** (in the existing class, which leaves one ranked book, `@catalog_book`)

```ruby
test "with a fixed length, adding short lists leaves an existing book's score alone" do
  @config.update!(typical_list_length: 35)
  before = score_for(@catalog_book)
  add_short_lists
  assert_equal before, score_for(@catalog_book)
end

test "with no fixed length, the median of all lists still sets the bonus" do
  List.stubs(:median_list_count).returns(35)
  from_median = score_for(@catalog_book)
  List.stubs(:median_list_count).returns(10)
  assert_operator score_for(@catalog_book), :>, from_median

  @config.update!(typical_list_length: 35)
  assert_equal from_median, score_for(@catalog_book)
end
```

`score_for(book)` runs the calculator, asserts success and returns that book's `RankedItem` score. `add_short_lists` creates enough active, unranked `Books::List` records with 3 items each to change `List.median_list_count(type: "Books::List")`, and asserts that it changed. The ranked list needs a weight well above 1 so the bonus is visible.

- [ ] **Step 4: Add to `create_year_test.rb`: a new year copies `typical_list_length` (use 35) from the latest year.**

- [ ] **Step 5: Run the three files. Expected: the new tests fail.**

- [ ] **Step 6: Implement.** Add the validation, `ListLengthRule` and the reader beside `voter_count_rule`. `Calculator#call` passes `ranking_configuration.list_length_rule.length`; delete its `median_list_count` method, which nothing else calls. `CreateYear#build_configuration` copies the column.

- [ ] **Step 7: Run `bin/rails test test/models test/lib/item_rankings test/lib/services/ranking_configurations test/lib/actions`. Expected: PASS.**

- [ ] **Step 8: Commit** `Rankings: optional fixed typical list length`

---

### Task 2: Admin form, member form and API

**Files:**
- Modify: `app/models/ranking_configuration.rb` (`RANKING_SETTINGS`), `app/controllers/admin/ranking_configurations_controller.rb`, `app/controllers/concerns/api/rankings.rb`, `config/api/v1/openapi.yaml`
- Modify: `app/views/admin/ranking_configurations/{_form,show}.html.erb`, `app/views/my/ranking_configurations/{_form,show}.html.erb`
- Test: `test/models/ranking_configuration_test.rb`, `test/controllers/admin/books/ranking_configurations_controller_test.rb`, `test/controllers/my/ranking_configurations_controller_test.rb`, `test/controllers/api/v1/books/my/ranking_configurations_controller_test.rb`
- Test: `e2e/tests/books/admin/ranking-configurations.spec.ts`, `e2e/tests/books/member/ranking-configurations.spec.ts`

**Interfaces:**
- Consumes: the `typical_list_length` column and its validation from Task 1.

- [ ] **Step 1: Write the failing tests**, next to the matching `voter_count_full_credit` tests and with the same shape:
  - `RANKING_SETTINGS` ends with `typical_list_length` (rename that test to "nine").
  - Admin update: `"35"` stores 35; `""` stores nil; `"1"` is a 422 and stores nothing.
  - Member update: `"35"` stores 35 and sets `needs_refresh?`; `""` stores nil; `"1"` is a 422. `new` from the official ranking pre-fills 35. `show` renders with the number set and with it blank.
  - API: 35 round-trips through create, show and update; null is accepted; `"35"` and `2.5` are a 400; `1` is a 422 matching `/typical list length/i`; a ranking started from the official one copies 35.

- [ ] **Step 2: Run the four Ruby files. Expected: the new tests fail.**

- [ ] **Step 3: Implement the settings list, admin permit and API types.** `SETTING_TYPES`: nil or Integer. `SETTING_DESCRIPTIONS`: `"an integer or null"`. In `openapi.yaml`, add it to `MyRankingSettings` (`required` and `properties`), to `MyRankingSettingsChange`, and to the `createMyRankingConfiguration` MCP description. Property description: `"How long a typical list is, for the position bonus; 2 to 10,000. Higher makes position on a list matter less. Null uses the median length of all lists."`

- [ ] **Step 4: Implement the forms and show pages.** Put the field straight after the bonus pool in all four, since the two work together. Copy the markup of the full-credit field, with `min: 2, max: 10_000, step: 1`.
  - Admin label "Typical List Length", placeholder "Median", help: `A higher number makes position on a list matter less. Leave blank to use the median length of all lists, which moves as lists are added.` Show page: the number or "Median".
  - Member label "Typical list length", help: `Sets how big the bonus for a high position is. A higher number makes position matter less. Leave blank to use the median length of all lists on the site, which moves as lists are added.` Show page: the number or "median of all lists".

- [ ] **Step 5: Extend the two E2E specs** where they set the full-credit number: also fill 35 and expect 35 on the show page.

- [ ] **Step 6: Run the four Ruby files plus `test/controllers/api test/lint`. Expected: PASS.**

- [ ] **Step 7: Commit** `Rankings: edit the typical list length in admin, member settings and the API`

---

### Task 3: Explain it on the public rankings page

**Files:**
- Modify: `app/lib/services/ranking_configuration/explainer_data.rb`
- Modify: `app/components/rankings/page_component.html.erb`, `score_curve_component.{rb,html.erb}`, `configuration_facts_component.{rb,html.erb}`
- Test: `test/lib/services/ranking_configuration/explainer_data_test.rb`, `test/components/rankings/{score_curve,configuration_facts}_component_test.rb`

**Interfaces:**
- Consumes: `RankingConfiguration#list_length_rule` from Task 1.
- Produces: `ExplainerData::Data#list_length_rule` (primary) and `#list_length_rules` (`{configuration => ListLengthRule}`), replacing `median_list_count` and `median_list_counts`. Each configuration's rule is computed once.
- Produces: `ScoreCurveComponent.new(curve:, media_nouns:, list_length_rule:)` and `ConfigurationFactsComponent.new(configurations:, list_length_rules:, voter_count_rules:)`.

- [ ] **Step 1: Write the failing `ExplainerData` tests.** Convert the two `median_list_counts` tests to `list_length_rules`. Add: with `typical_list_length: 35`, the rule is fixed at 35 and `score_curve.list_length` is 35; with `List.median_list_count` stubbed to 0, the call succeeds and `score_curve.list_length` is 2.

- [ ] **Step 2: Write the failing component tests** (`render_curve(fixed:, length:)` is a new helper that renders `@curve` with that rule)

```ruby
# score_curve_component_test.rb
test "explains a fixed typical list length" do
  render_curve(fixed: true, length: 35)
  assert_text "typical list length, which we have set to 35"
  assert_text "adding new lists does not change"
end

test "explains a median typical list length" do
  render_curve(fixed: false, length: 100)
  assert_text "typical list length, which is the median length of all our lists, currently 100"
  assert_no_text "we have set"
end

# configuration_facts_component_test.rb
test "labels each typical list length as set by us or as a median" do
  books = ranking_configurations(:books_global)
  albums = ranking_configurations(:music_albums_global)
  rule = RankingConfiguration::ListLengthRule
  render_component(configurations: [books, albums], list_length_rules: {
    books => rule.new(fixed: true, length: 35), albums => rule.new(fixed: false, length: 275.5)
  })
  row = page.find("tr", text: "Typical list length")
  assert_text(row, "35 (set by us)")
  assert_text(row, "275.5 (median of all lists)")
end
```

- [ ] **Step 3: Run the three files. Expected: the new tests fail.**

- [ ] **Step 4: Implement `ExplainerData`,** including `score_curve`, which keeps its floor of 2.

- [ ] **Step 5: Add the copy.** In `ScoreCurveComponent`, as a new last paragraph:
  - Both: `The size of that bonus depends on one number: the typical list length, which …`
  - Fixed: `… we have set to <strong>35</strong>. A higher number would make position matter less. We chose a fixed number so that adding new lists does not change what a high position is worth on the lists already here.`
  - Median: `… is the median length of all our lists, currently <strong>100</strong>. A higher number makes position matter less, so the bonus shifts slightly as we add lists.`

  In the settings table, under the row name "Typical list length", in small muted text: `Sets the size of the bonus for a high position. Higher means position matters less.` Values read "35 (set by us)" or "100 (median of all lists)". In the stat at the top of the page, add a `stat-desc`: "set by us, used for scoring" or "median of all lists".

- [ ] **Step 6: Run `bin/rails test test/components/rankings test/lib/services/ranking_configuration` and every test that requests `/rankings`. Expected: PASS.** `grep -rn "median_list_count" app` finds only `app/models/list.rb` and `app/models/ranking_configuration.rb`.

- [ ] **Step 7: Add E2E coverage.** In the spec that opens the books `/rankings` page, expect the settings table's "Typical list length" row to be visible.

- [ ] **Step 8: Commit** `Rankings page: explain the typical list length`

---

### Task 4: Documentation and final checks

**Files:**
- Modify: `docs/features/rankings.md`, `docs/features/user-ranking-configurations.md`, `docs/features/year-rankings.md`, `docs/launch-todo.md`, `docs/manifest.yml`

- [ ] **Step 1: `rankings.md`.** Replace the `median_list_count()` method line and "Uses median list count for algorithm optimization". Add the setting to both parameter lists. Add a short section, "Typical list length", covering: the two modes; that first place is worth about `12 / length` of the list's weight at exponent 3 and pool 3; that blank rankings are rescored whenever lists are added; and what happened on 2026-12-27. Link the spec.
- [ ] **Step 2: `user-ranking-configurations.md`:** nine settings; describe this one and say that blank means the median of all lists on the site, not of the member's own lists. **`year-rankings.md`:** new years copy it from the latest year.
- [ ] **Step 3: `launch-todo.md`, section 4, new step 43, "Fixed typical list length. Shane runs with `!`, after the deploy":**
  1. In the admin, set Typical List Length to 35 on the main books ranking and save.
  2. In a production console in the web container, set it on every year ranking, one validated save at a time: `Books::RankingConfiguration.year_rankings.each { |c| c.update!(typical_list_length: 35) }.size`. Expect 57.
  3. `bin/rails "dynamic_lists:regenerate[Books::RankingConfiguration]"`. It recalculates every year, then queues one refresh of the main ranking.
  4. Check the top three: *Ulysses*, *The Great Gatsby*, *In Search of Lost Time*, unless lists added since 12-27 moved them. To undo, clear the numbers and repeat step 3.
- [ ] **Step 4: Add "typical list length" to the `rankings.md` summary in `manifest.yml`.**
- [ ] **Step 5: Run the full checks from `web-app/`:** `bin/rails test`, `bundle exec standardrb`, `CI=1 bin/rails zeitwerk:check`. Expected: no failures, offenses or new warnings.
- [ ] **Step 6: Run the E2E specs touched in Tasks 2 and 3.** First confirm port 3000 is free or belongs to this worktree (`AGENTS.md`). If another checkout holds it, stop and tell Shane.
- [ ] **Step 7: Open `/rankings` on books and music locally and read the new copy in place,** with books set to a fixed number and then blank again.
- [ ] **Step 8: Commit** `Docs: fixed typical list length`. Do not push or open a PR until Shane asks.
