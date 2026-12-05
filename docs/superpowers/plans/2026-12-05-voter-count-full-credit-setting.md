# Voter-Count Full-Credit Setting Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A ranking configuration can name a fixed voter count at which the voter-count penalty reaches zero, with a tunable curve, while a blank setting keeps today's median rule exactly.

**Architecture:** Two columns on `ranking_configurations`. One reader on the model (`#voter_count_rule`) answers "what does this ranking measure voter counts against"; the weight calculator, the audit prompts and the public explainer all read it. The two columns join `RANKING_SETTINGS`, which already drives the member form, the member API and the copy made from the official ranking; the admin form lists fields by hand.

**Tech Stack:** Rails 8, Minitest + fixtures + Mocha, ViewComponent, DaisyUI 5 / Tailwind 4, Playwright, OpenAPI YAML (`config/api/v1/openapi.yaml`).

**Spec:** `docs/superpowers/specs/2026-12-05-voter-count-full-credit-setting-design.md`

## Global Constraints

- Run every Rails, yarn and Playwright command from `web-app/`. Docs are in `docs/` at the repository root.
- **Nothing changes at deploy.** Column defaults are `NULL` and `1.5`; with `voter_count_full_credit` nil every weight, stored detail hash and prompt sentence is what it is today. Existing voter-count tests must pass unedited unless a task names the edit.
- **A list at or above the full-credit number pays 0.** One voter (or fewer) pays the maximum in both modes. A nil `number_of_voters` pays nothing in both modes.
- Fixed-mode formula: `max × (1 − ln(voters) / ln(N))^k`, clamped to `0..max`.
- Validation ranges: `voter_count_full_credit` integer 2..1,000,000 or nil; `voter_count_curve_exponent` > 0 and ≤ 10, never nil.
- No domain check (`Books::`) is added anywhere for this feature. The books waivers already in the calculator stay as they are.
- Do not add the new columns to `Services::BooksMigration::RankingConfigurationTransformer`.
- Use the Rails migration generator. `bin/rails db:migrate` runs annotaterb; never set `ANNOTATERB_SKIP_ON_DB_TASKS`, never hand-write a schema block. The dev database is shared between worktrees: if the annotation diff shows columns this branch's `schema.rb` does not have, delete only those lines.
- Lint with `bundle exec standardrb` (not rubocop). Minitest is 6: use `assert_nil`, never `assert_equal nil`.
- New form markup copies the neighbouring fields' DaisyUI 5 classes (`fieldset`, `fieldset-legend`, `input`, `label`); none of the removed v4 classes.
- Before `yarn test:e2e`, confirm port 3000 belongs to this worktree (command in `AGENTS.md`, "Running agents in parallel"). If another checkout holds it, stop and report; do not kill it or use another port.
- Commit after each task on branch `worktree-voter-count-benchmark-setting`. Never commit to `main`, never push.

## Review Focus

1. **A voter count of 0 on a fixed ranking.** `ln(0)` is −∞; the list must pay the maximum through the `<= 1` branch, not raise or pay 0. (Test in Task 2.)
2. **The smallest legal setting, `N = 2`.** Two voters pay 0, one pays the maximum, and nothing divides by zero. (Test in Task 2; `N = 1` is refused in Task 1.)
3. **A blank form field.** Submitting `""` for the full-credit number from the member or admin form must store nil (median), not 0 and not a validation error. (Tests in Tasks 3 and 5.)
4. **Switching a ranking back to blank.** After a number is set and weights are calculated, clearing it and recalculating must return the same weight and the same `calculation` keys as before the number was set. (Test in Task 2.)
5. **An exponent with no number.** Changing `voter_count_curve_exponent` while `voter_count_full_credit` is nil must not change any weight. (Test in Task 2.)

---

### Task 1: Columns, validations and the rule reader

**Files:**
- Create: `web-app/db/migrate/<timestamp>_add_voter_count_settings_to_ranking_configurations.rb` (generator)
- Modify: `web-app/app/models/ranking_configuration.rb` (and the annotation blocks annotaterb rewrites)
- Test: `web-app/test/models/ranking_configuration_test.rb`

**Interfaces:**
- Produces:
  - Columns `voter_count_full_credit` (integer, null) and `voter_count_curve_exponent` (decimal(10,2), null: false, default 1.5).
  - `RankingConfiguration::VoterCountRule = Data.define(:fixed, :full_credit, :exponent)` with `#fixed?` returning `fixed`.
  - `RankingConfiguration#voter_count_rule -> VoterCountRule`. Fixed: `fixed: true, full_credit: <Integer>, exponent: <Float>`. Median: `fixed: false, full_credit: median_voter_count (Numeric or nil), exponent: nil`. It must not call `median_voter_count` when a number is set.
  - `RankingConfiguration::DEFAULT_MEDIAN_VOTER_COUNT = 50` (the fallback the calculator and prompts use when a median ranking has no counted lists).
- `RANKING_SETTINGS` is **not** changed in this task (Task 4 does it, together with the API that reads it).

- [ ] **Step 1: Write the failing tests** in `test/models/ranking_configuration_test.rb`

```ruby
test "voter_count_full_credit is optional and must be an integer from 2 to 1,000,000" do
  config = ranking_configurations(:books_global)
  [nil, 2, 100, 1_000_000].each { |v| config.voter_count_full_credit = v; assert config.valid?, "#{v.inspect} should be valid" }
  [1, 0, -5, 1_000_001, 2.5].each { |v| config.voter_count_full_credit = v; assert_not config.valid?, "#{v.inspect} should be invalid" }
end

test "voter_count_curve_exponent defaults to 1.5 and must be above 0 and at most 10" do
  assert_equal 1.5, Books::RankingConfiguration.new.voter_count_curve_exponent.to_f
  config = ranking_configurations(:books_global)
  [0.01, 1, 10].each { |v| config.voter_count_curve_exponent = v; assert config.valid? }
  [nil, 0, -1, 10.01].each { |v| config.voter_count_curve_exponent = v; assert_not config.valid? }
end

test "voter_count_rule is the median rule when no number is set" do
  config = ranking_configurations(:books_global)
  config.stubs(:median_voter_count).returns(16.0)
  rule = config.voter_count_rule
  assert_not rule.fixed?
  assert_equal 16.0, rule.full_credit
  assert_nil rule.exponent
end

test "voter_count_rule carries nil when a median ranking has no counted lists" do
  config = ranking_configurations(:books_global)
  config.stubs(:median_voter_count).returns(nil)
  assert_nil config.voter_count_rule.full_credit
end

test "voter_count_rule is the fixed rule when a number is set, without computing the median" do
  config = ranking_configurations(:books_global)
  config.assign_attributes(voter_count_full_credit: 100, voter_count_curve_exponent: 1.5)
  config.expects(:median_voter_count).never
  rule = config.voter_count_rule
  assert rule.fixed?
  assert_equal 100, rule.full_credit
  assert_equal 1.5, rule.exponent
  assert_kind_of Float, rule.exponent
end
```

- [ ] **Step 2: Run them, expect failure** — `bin/rails test test/models/ranking_configuration_test.rb` → `NoMethodError`/unknown attribute.

- [ ] **Step 3: Generate and edit the migration**

`bin/rails generate migration AddVoterCountSettingsToRankingConfigurations voter_count_full_credit:integer voter_count_curve_exponent:decimal`, then make the second column `precision: 10, scale: 2, null: false, default: 1.5`. Run `bin/rails db:migrate` and check the annotation diff per Global Constraints.

- [ ] **Step 4: Add the validations, `VoterCountRule`, `DEFAULT_MEDIAN_VOTER_COUNT` and `#voter_count_rule`** to `RankingConfiguration`. Put a short comment above `#voter_count_rule` saying the calculator, the audit prompts and the explainer read the rule from here so they cannot drift.

- [ ] **Step 5: Run** `bin/rails test test/models/ranking_configuration_test.rb` → PASS; `bundle exec standardrb`.

- [ ] **Step 6: Commit** — "Ranking configurations store a voter-count full-credit number and curve exponent".

---

### Task 2: The fixed-number curve in the weight calculator

**Files:**
- Modify: `web-app/app/lib/rankings/weight_calculator_v1.rb`
- Modify: `docs/features/rankings.md`
- Test: `web-app/test/lib/rankings/weight_calculator_v1_test.rb`

**Interfaces:**
- Consumes: `ranking_configuration.voter_count_rule`, `RankingConfiguration::DEFAULT_MEDIAN_VOTER_COUNT` (Task 1).
- Produces: one private method `voter_count_penalty(voter_count, max_penalty) -> [penalty_value, calculation_details]` used by both `calculate_voter_count_penalty_with_calculation_details` and `calculate_voter_count_penalty_for_penalty` (the latter takes `.first`, as `calculate_temporal_coverage_penalty_for_penalty` does).
- `calculation_details` in fixed mode (string keys):
  - `voter_count <= 1`: `{"voter_count", "full_credit_voter_count", "formula" => "max_value (voter_count <= 1)"}`
  - `voter_count >= N`: `{"voter_count", "full_credit_voter_count", "formula" => "0 (voter_count >= full_credit_voter_count)"}`
  - between: `{"voter_count", "full_credit_voter_count", "exponent", "log_ratio", "formula" => "max_value * ((1.0 - ln(voter_count) / ln(full_credit_voter_count)) ** exponent)"}`
- Median mode: the hashes, keys and values are byte-for-byte what they are today (`median_voter_count`, `ratio`, `exponent` 2.0, the three existing formula strings).

- [ ] **Step 1: Write the failing tests.** Add a helper beside the existing waiver helpers and these tests:

```ruby
# A clean music configuration (no fixture penalties) charging the voter-count curve at 85.
def voter_curve_ranked_list(voters:, full_credit: nil, exponent: 1.5)
  config = Music::Albums::RankingConfiguration.create!(name: "Curve #{SecureRandom.hex(4)}", global: true,
    min_list_weight: 1, voter_count_full_credit: full_credit, voter_count_curve_exponent: exponent)
  penalty = Global::Penalty.create!(name: "Voter count #{SecureRandom.hex(4)}", dynamic_type: :number_of_voters)
  PenaltyApplication.create!(penalty: penalty, ranking_configuration: config, value: 85)
  list = Music::Albums::List.create!(name: "Curve #{SecureRandom.hex(4)}", status: :approved, number_of_voters: voters)
  RankedList.create!(list: list, ranking_configuration: config)
end

def voter_calculation(ranked_list)
  ranked_list.reload.calculated_weight_details["penalties"].find { |p| p["source"] == "dynamic_voter_count" }&.fetch("calculation")
end

test "a fixed full-credit number charges the log curve below it" do
  # 85 * (1 - ln(10)/ln(100))^1.5 = 30.05; 85 * (1 - ln(50)/ln(100))^1.5 = 4.96
  assert_equal 70, WeightCalculatorV1.new(voter_curve_ranked_list(voters: 10, full_credit: 100)).call
  assert_equal 95, WeightCalculatorV1.new(voter_curve_ranked_list(voters: 50, full_credit: 100)).call
end

test "a list at or above the full-credit number pays nothing" do
  [100, 101, 750_000].each do |voters|
    assert_equal 100, WeightCalculatorV1.new(voter_curve_ranked_list(voters: voters, full_credit: 100)).call
  end
end

test "one voter or none pays the maximum on a fixed ranking" do
  [1, 0].each do |voters|
    assert_equal 15, WeightCalculatorV1.new(voter_curve_ranked_list(voters: voters, full_credit: 100)).call
  end
end

test "the exponent changes the fixed curve: higher is gentler" do
  # k = 2.0 at 10 voters: 85 * 0.25 = 21.25
  assert_equal 79, WeightCalculatorV1.new(voter_curve_ranked_list(voters: 10, full_credit: 100, exponent: 2.0)).call
end

test "a full-credit number of 2 charges one voter the maximum and two voters nothing" do
  assert_equal 15, WeightCalculatorV1.new(voter_curve_ranked_list(voters: 1, full_credit: 2)).call
  assert_equal 100, WeightCalculatorV1.new(voter_curve_ranked_list(voters: 2, full_credit: 2)).call
end

test "a nil voter count pays nothing on a fixed ranking" do
  assert_equal 100, WeightCalculatorV1.new(voter_curve_ranked_list(voters: nil, full_credit: 100)).call
end

test "a fixed ranking never computes the median" do
  ranked = voter_curve_ranked_list(voters: 10, full_credit: 100)
  RankingConfiguration.any_instance.expects(:median_voter_count).never
  WeightCalculatorV1.new(ranked).call
end

test "fixed-mode details record the number, the exponent and the formula" do
  ranked = voter_curve_ranked_list(voters: 10, full_credit: 100)
  WeightCalculatorV1.new(ranked).call
  calc = voter_calculation(ranked)
  assert_equal 10, calc["voter_count"]
  assert_equal 100, calc["full_credit_voter_count"]
  assert_equal 1.5, calc["exponent"]
  assert_in_delta 0.5, calc["log_ratio"], 0.0001
  assert_equal "max_value * ((1.0 - ln(voter_count) / ln(full_credit_voter_count)) ** exponent)", calc["formula"]
  assert_not calc.key?("median_voter_count")
end

test "the exponent is ignored while no full-credit number is set" do
  ranked = voter_curve_ranked_list(voters: 10, full_credit: nil, exponent: 9.0)
  other = Music::Albums::List.create!(name: "Big #{SecureRandom.hex(4)}", status: :approved, number_of_voters: 40)
  RankedList.create!(list: other, ranking_configuration: ranked.ranking_configuration)
  # median of [10, 40] = 25.0; 85 * (1 - 10/25)^2 = 30.6
  assert_equal 69, WeightCalculatorV1.new(ranked).call
  calc = voter_calculation(ranked)
  assert_equal 25.0, calc["median_voter_count"]
  assert_equal 2.0, calc["exponent"]
end

test "clearing the full-credit number returns the median rule's weight and details" do
  ranked = voter_curve_ranked_list(voters: 10)
  other = Music::Albums::List.create!(name: "Big #{SecureRandom.hex(4)}", status: :approved, number_of_voters: 40)
  RankedList.create!(list: other, ranking_configuration: ranked.ranking_configuration)
  before_weight = WeightCalculatorV1.new(ranked).call
  before_calc = voter_calculation(ranked)

  ranked.ranking_configuration.update!(voter_count_full_credit: 100)
  assert_equal 70, WeightCalculatorV1.new(ranked.reload).call

  ranked.ranking_configuration.update!(voter_count_full_credit: nil)
  assert_equal before_weight, WeightCalculatorV1.new(ranked.reload).call
  assert_equal before_calc, voter_calculation(ranked)
end

test "the one-voter waiver still applies on a fixed books ranking" do
  ranked = single_voter_ranked_list(voters: 1)
  ranked.ranking_configuration.update!(voter_count_full_credit: 100)
  WeightCalculatorV1.new(ranked.reload).call
  assert_equal ["single_voter"], ranked.reload.calculated_weight_details["waived_penalties"].map { |w| w["reason"] }
end
```

- [ ] **Step 2: Run, expect failure** — `bin/rails test test/lib/rankings/weight_calculator_v1_test.rb` → the fixed-mode tests fail (weights come out 100, keys missing).

- [ ] **Step 3: Implement `voter_count_penalty(voter_count, max_penalty)`** and route both existing methods through it. Median branch: move today's code unchanged, with `rule.full_credit || RankingConfiguration::DEFAULT_MEDIAN_VOTER_COUNT` in place of the inline `|| 50`. Read `voter_count_rule` once per calculator instance (memoize) so the median query does not run twice. Drop the `exponent: 2.0` keyword argument from the two existing methods; the median branch keeps 2.0 as a literal.

- [ ] **Step 4: Reword the two comments** above `BOOKS_CROWD_VOTER_THRESHOLD` ("no error in a count this large reaches the median") and `BOOKS_SINGLE_VOTER_LOCATION_PENALTY_ID` to say "the count where the voter penalty starts" instead of "the median". No behaviour change.

- [ ] **Step 5: Run** `bin/rails test test/lib/rankings/weight_calculator_v1_test.rb` → PASS, including every pre-existing voter-count test unedited.

- [ ] **Step 6: Document the rule** in `docs/features/rankings.md`, next to the existing bullets about `number_of_voters` (around line 169): the two modes, the formula, the two columns, that blank means the median with the unchanged formula, and a pointer to the spec.

- [ ] **Step 7: Commit** — "Voter-count penalty fades to a fixed full-credit number when the ranking sets one".

---

### Task 3: Admin form, admin show page and next-year copy

**Files:**
- Modify: `web-app/app/controllers/admin/ranking_configurations_controller.rb` (`ranking_configuration_params`)
- Modify: `web-app/app/views/admin/ranking_configurations/_form.html.erb` (after the Min List Weight block, ~line 210)
- Modify: `web-app/app/views/admin/ranking_configurations/show.html.erb` (after Min List Weight, ~line 205)
- Modify: `web-app/app/lib/actions/admin/create_next_year_configuration.rb` (~line 107)
- Test: `web-app/test/controllers/admin/books/ranking_configurations_controller_test.rb`, `web-app/test/lib/actions/admin/create_next_year_configuration_test.rb`
- E2E: `web-app/e2e/tests/books/admin/ranking-configurations.spec.ts`

**Interfaces:**
- Consumes: the two columns (Task 1).
- Produces: admin params `ranking_configuration[voter_count_full_credit]` and `ranking_configuration[voter_count_curve_exponent]`.

- [ ] **Step 1: Write the failing tests**

Admin controller (sign in the way "permits year and secondary cutoff on update" does; `@rc` is `books_global`):

```ruby
test "update stores the voter-count full-credit number and curve exponent" do
  patch admin_books_ranking_configuration_path(@rc), params: {ranking_configuration: {voter_count_full_credit: "100", voter_count_curve_exponent: "2.0"}}
  @rc.reload
  assert_equal 100, @rc.voter_count_full_credit
  assert_equal 2.0, @rc.voter_count_curve_exponent.to_f
end

test "update with a blank full-credit number stores nil" do
  @rc.update_columns(voter_count_full_credit: 100)
  patch admin_books_ranking_configuration_path(@rc), params: {ranking_configuration: {voter_count_full_credit: ""}}
  assert_nil @rc.reload.voter_count_full_credit
end
```

Next-year action (beside "copies tuned settings from the previous year, not from main"):

```ruby
test "copies the voter-count settings from the previous year" do
  @year_2025.update_columns(voter_count_full_credit: 60, voter_count_curve_exponent: 2.0)
  created = run_action(@main).data[:ranking_configuration]
  assert_equal 60, created.voter_count_full_credit
  assert_equal 2.0, created.voter_count_curve_exponent.to_f
end
```

- [ ] **Step 2: Run, expect failure** — both files.

- [ ] **Step 3: Permit the two params, copy both in `CreateNextYearConfiguration`, and add the form fields and show rows.**

Form copy (same markup pattern as the Min List Weight block):
- Label "Voters For Full Credit"; `number_field`, `min: 2`, `max: 1_000_000`, `step: 1`, `placeholder: "Median"`; hint "Voters at which the voter-count penalty reaches 0. Leave blank to use the median of this configuration's lists."
- Label "Voter Count Curve Exponent" (required); `number_field`, `min: 0.01`, `max: 10`, `step: 0.01`; hint "Only used when a full-credit number is set. Higher is gentler on mid-sized panels (0.01-10)."

Show page: "Voters For Full Credit" → the number, or "Median" when nil; "Voter Count Curve Exponent" → the value.

- [ ] **Step 4: Run** both test files → PASS.

- [ ] **Step 5: Extend the E2E** "updates a ranking configuration" test: on the edit page fill `input[name="ranking_configuration[voter_count_full_credit]"]` with `100`, submit, and expect the show page to contain "Voters For Full Credit" with `100`. Run `yarn test:e2e e2e/tests/books/admin/ranking-configurations.spec.ts` after the port check (start the app with `yarn build:all` then `bin/rails server` if the port is free).

- [ ] **Step 6: Commit** — "Admin can set a ranking's voter-count full-credit number and curve exponent".

---

### Task 4: The settings join `RANKING_SETTINGS`, the member API and the OpenAPI document

**Files:**
- Modify: `web-app/app/models/ranking_configuration.rb` (`RANKING_SETTINGS` and its comment)
- Modify: `web-app/app/controllers/concerns/api/rankings.rb` (`SETTING_TYPES`, `SETTING_DESCRIPTIONS`)
- Modify: `web-app/config/api/v1/openapi.yaml` (`MyRankingSettings` ~line 3321, `MyRankingSettingsChange` ~line 3393, and every prose list of the settings: line ~2015 and any other match of `max_list_dates_penalty_percentage`)
- Test: `web-app/test/models/ranking_configuration_test.rb` (~line 621), `web-app/test/controllers/api/v1/books/my/ranking_configurations_controller_test.rb`

**Interfaces:**
- Consumes: columns and validations (Task 1).
- Produces: `RANKING_SETTINGS` now ends with `voter_count_full_credit voter_count_curve_exponent` (eight names). API `settings.voter_count_full_credit` is an integer or null; `settings.voter_count_curve_exponent` is a number. Task 5 relies on the member controller permitting both through `RANKING_SETTINGS`.

- [ ] **Step 1: Write the failing tests**

Model: change "RANKING_SETTINGS names the six user-tunable attributes" to expect the eight names in order (rename the test to "the eight").

API (reuse the file's `@headers` and `json` helpers):

```ruby
test "voter-count settings round-trip through create, show and update" do
  post "/api/v1/my/ranking_configurations", params: {name: "Fixed", start: "scratch", settings: {voter_count_full_credit: 100, voter_count_curve_exponent: 2.0}}, as: :json, headers: @headers
  assert_response :created
  assert_equal 100, json[:data][:settings][:voter_count_full_credit]
  assert_equal 2.0, json[:data][:settings][:voter_count_curve_exponent]

  patch "/api/v1/my/ranking_configurations/#{json[:data][:id]}", params: {settings: {voter_count_full_credit: nil}}, as: :json, headers: @headers
  assert_response :success
  assert_nil json[:data][:settings][:voter_count_full_credit]
end

test "voter-count settings refuse the wrong type with a 400 and an out-of-range value with a 422" do
  [{voter_count_full_credit: "100"}, {voter_count_full_credit: 2.5}, {voter_count_curve_exponent: nil}, {voter_count_curve_exponent: "2"}].each do |settings|
    post "/api/v1/my/ranking_configurations", params: {name: "Bad", settings: settings}, as: :json, headers: @headers
    assert_response :bad_request
    assert_match(/settings\.#{settings.keys.first}/, json[:detail])
  end
  [{voter_count_full_credit: 1}, {voter_count_curve_exponent: 0}].each do |settings|
    post "/api/v1/my/ranking_configurations", params: {name: "Bad", settings: settings}, as: :json, headers: @headers
    assert_response :unprocessable_entity
  end
end

test "a ranking started from the official one copies its voter-count settings" do
  ::Books::RankingConfiguration.default_primary.update_columns(voter_count_full_credit: 100, voter_count_curve_exponent: 2.0)
  post "/api/v1/my/ranking_configurations", params: {name: "Copy"}, as: :json, headers: @headers
  assert_response :created
  assert_equal 100, json[:data][:settings][:voter_count_full_credit]
  assert_equal 2.0, json[:data][:settings][:voter_count_curve_exponent]
end
```

- [ ] **Step 2: Run, expect failure** — both files.

- [ ] **Step 3: Implement.** Add the two names to `RANKING_SETTINGS` (update its comment's count if it states one). `SETTING_TYPES`: integer-or-nil and Numeric; `SETTING_DESCRIPTIONS`: "an integer or null" and "a number". OpenAPI:
  - `MyRankingSettings`: add both to `required` and `properties` — `voter_count_full_credit: {type: [integer, "null"], description: "Voters at which the voter-count penalty reaches 0; 2 to 1,000,000. Null uses the median voter count of the ranking's lists."}` and `voter_count_curve_exponent: {type: number, description: "Shape of the voter-count curve when voter_count_full_credit is set; above 0, at most 10. Higher is gentler on mid-sized panels."}`.
  - `MyRankingSettingsChange`: `voter_count_full_credit: {type: [integer, "null"]}`, `voter_count_curve_exponent: {type: number}`.
  - Every prose list of setting names gains the two names.

- [ ] **Step 4: Run** the two files plus the document checks: `bin/rails test test/models/ranking_configuration_test.rb test/controllers/api/v1/books/my test/lib/api test/integration/api test/lib/mcp test/controllers/developers_controller_test.rb` → PASS. Fix any test that pins the old six-name list by adding the two names.

- [ ] **Step 5: Commit** — "Member API and settings list carry the voter-count settings".

---

### Task 5: Member form and member show page

**Files:**
- Modify: `web-app/app/views/my/ranking_configurations/_form.html.erb` (Settings card, after the "Lowest possible weight" fieldset)
- Modify: `web-app/app/views/my/ranking_configurations/show.html.erb` (~line 49)
- Modify: `docs/features/user-ranking-configurations.md`
- Test: `web-app/test/controllers/my/ranking_configurations_controller_test.rb`
- E2E: `web-app/e2e/tests/books/member/ranking-configurations.spec.ts`

**Interfaces:**
- Consumes: `RANKING_SETTINGS` including the two names (Task 4), so `configuration_params` and `new_defaults` already carry them.

- [ ] **Step 1: Write the failing tests** (reuse the file's `valid_attributes`, `@config`, `@primary`, and sign in as the neighbouring update tests do):

```ruby
test "update stores the voter-count settings and marks the ranking for refresh" do
  @config.update_columns(needs_refresh: false)
  patch my_ranking_configuration_path(@config), params: {ranking_configuration: valid_attributes(voter_count_full_credit: "100", voter_count_curve_exponent: "2.0")}
  @config.reload
  assert_equal 100, @config.voter_count_full_credit
  assert_equal 2.0, @config.voter_count_curve_exponent.to_f
  assert @config.needs_refresh?
end

test "a blank full-credit number stores nil" do
  @config.update_columns(voter_count_full_credit: 100)
  patch my_ranking_configuration_path(@config), params: {ranking_configuration: valid_attributes(voter_count_full_credit: "")}
  assert_nil @config.reload.voter_count_full_credit
end

test "new from the official ranking pre-fills its voter-count settings" do
  @primary.update_columns(voter_count_full_credit: 100, voter_count_curve_exponent: 2.0)
  sign_in_as @owner, stub_auth: true
  get new_my_ranking_configuration_path
  form = @controller.view_assigns["ranking_configuration"]
  assert_equal 100, form.voter_count_full_credit
  assert_equal 2.0, form.voter_count_curve_exponent.to_f
end

test "an out-of-range full-credit number re-renders the form" do
  patch my_ranking_configuration_path(@config), params: {ranking_configuration: valid_attributes(voter_count_full_credit: "1")}
  assert_response :unprocessable_entity
end
```

- [ ] **Step 2: Run, expect failure** where the views matter (the E2E in step 5); the controller tests may already pass through `RANKING_SETTINGS` — that is fine, keep them.

- [ ] **Step 3: Add the two fieldsets** to the form, in the neighbouring fieldsets' exact markup pattern (label with `fieldset-legend`, `number_field`, help `<p>`, errors `<div>` with `aria-describedby` ids `ranking-voter-credit-help`/`-errors` and `ranking-voter-curve-help`/`-errors`):

- "Voters needed for full credit" — `min: 2, max: 1_000_000, step: 1`, not required. Help: "A list with this many voters or more pays no voter-count penalty; smaller panels pay more the smaller they are. Leave blank to use the median voter count of the lists in this ranking."
- "Voter-count curve (exponent)" — `min: 0.01, max: 10, step: 0.01`, required. Help: "How quickly the penalty fades as panels grow. Higher values go easier on mid-sized panels. Only used when a number is set above."

Neither help text states an official value (it differs by domain).

- [ ] **Step 4: Add two entries to the show page's settings `<dl>`:** "Voters needed for full credit" → the number, or "median of its lists" when nil; "Voter-count curve" → the exponent, shown only when a number is set.

- [ ] **Step 5: Extend the E2E** "create from scratch, tune, manage lists, refresh, share": after creation, open Edit, fill `getByLabel('Voters needed for full credit')` with `100`, save, and expect the show page to show `100` beside "Voters needed for full credit". Run `yarn test:e2e e2e/tests/books/member/ranking-configurations.spec.ts` after the port check.

- [ ] **Step 6: Document** the two settings in `docs/features/user-ranking-configurations.md` (it says "the six algorithm settings" near the top: now eight; add what each does and that blank means the median).

- [ ] **Step 7: Run** `bin/rails test test/controllers/my` → PASS. **Commit** — "Members can set the voter-count full-credit number and curve on their rankings".

---

### Task 6: Audit prompts and penalty guidance state the ranking's rule

**Files:**
- Modify: `web-app/app/lib/services/agent_prompts.rb`
- Modify: `web-app/config/mcp/books/prompts/_list_research_rules.md.erb` (line 25)
- Modify: `web-app/config/mcp/books/prompts/new_lists.md.erb` (line 32)
- Modify: `web-app/config/penalties/guidance.yml` (ids 13 and 18)
- Modify: `docs/features/list-audits.md`
- Test: `web-app/test/lib/services/agent_prompts_test.rb`

**Interfaces:**
- Consumes: `voter_count_rule`, `DEFAULT_MEDIAN_VOTER_COUNT` (Task 1).
- Produces: `Services::AgentPrompts.voter_rule_sentence(ranking, ranking_label) -> String`, replacing `median_voters`. The partial `_list_research_rules` takes `voter_rule_sentence:` in place of `median_voters:` (it keeps `ranking_label:`).

Exact sentences:
- No ranking (`nil`): `The median number of voters on <label> is not available. A voter count above the median costs nothing. At or below it the voter penalty is its maximum times (1 - count / median) squared, and a count of 1 or fewer takes the full penalty.`
- Median ranking: the same with `is <median or 50>.` in place of `is not available.` (this is today's text, unchanged).
- Fixed ranking: `On <label> a list needs <N> voters to pay no voter penalty. Below that the penalty is its maximum times (1 - ln(count) / ln(<N>)) to the power <k>, and a count of 1 or fewer takes the full penalty.`

- [ ] **Step 1: Write the failing tests.** Replace "median_voters is nil without a ranking…" and update "render_partial passes its locals through" (it passes `median_voters: 7` today):

```ruby
test "voter_rule_sentence states the median rule, with 50 when the ranking has no counted lists" do
  rc = ranking_configurations(:books_global)
  rc.stubs(:median_voter_count).returns(120)
  assert_includes AgentPrompts.voter_rule_sentence(rc, "this ranking"), "The median number of voters on this ranking is 120."
  rc.stubs(:median_voter_count).returns(nil)
  assert_includes AgentPrompts.voter_rule_sentence(rc, "this ranking"), "is 50."
  assert_includes AgentPrompts.voter_rule_sentence(nil, "the main ranking"), "The median number of voters on the main ranking is not available."
end

test "voter_rule_sentence states the fixed rule when the ranking sets a number" do
  rc = ranking_configurations(:books_global)
  rc.assign_attributes(voter_count_full_credit: 100, voter_count_curve_exponent: 1.5)
  assert_equal "On this ranking a list needs 100 voters to pay no voter penalty. Below that the penalty is its maximum " \
    "times (1 - ln(count) / ln(100)) to the power 1.5, and a count of 1 or fewer takes the full penalty.",
    AgentPrompts.voter_rule_sentence(rc, "this ranking")
end

test "render_partial passes its locals through" do
  text = AgentPrompts.render_partial("list_research_rules", ranking_label: "X ranking", voter_rule_sentence: "SENTENCE-7")
  assert_includes text, "- SENTENCE-7"
end

test "the list prompts carry the fixed rule and drop the moving-median line when the ranking sets a number" do
  rc = ranking_configurations(:books_global)
  rc.update!(voter_count_full_credit: 100)
  prompt = AgentPrompts.for_new_lists(ranking_configuration: rc)
  assert_includes prompt, "On this ranking a list needs 100 voters to pay no voter penalty."
  refute_includes prompt, "median voter count moves"
  refute_includes prompt, "The median number of voters"
end

test "the new lists prompt keeps the moving-median line on a median ranking" do
  prompt = AgentPrompts.for_new_lists(ranking_configuration: ranking_configurations(:books_global))
  assert_includes prompt, "The median number of voters on this ranking is"
  assert_includes prompt, "median voter count moves as lists are added"
end
```

`books_global` is the books primary in fixtures, so add to the fixed-rule prompt test: `assert_includes AgentPrompts.for_list_audit, "On the main ranking a list needs 100 voters to pay no voter penalty."`

- [ ] **Step 2: Run, expect failure** — `bin/rails test test/lib/services/agent_prompts_test.rb`.

- [ ] **Step 3: Implement** `voter_rule_sentence`, remove `median_voters`, pass the sentence into the partial from `for_list_audit` and `for_new_lists`, make line 25 of the partial `- <%= voter_rule_sentence %>`, and wrap line 32 of `new_lists.md.erb` in `<% unless ranking.voter_count_rule.fixed? -%>` … `<% end -%>` (mind the blank lines around it so a fixed ranking's prompt has no double gap).

- [ ] **Step 4: Edit `guidance.yml`.** Penalty 13: replace "it shrinks to 0 at the configuration's median voter count" with "it shrinks to 0 at the ranking's full-credit voter count: a fixed number where the ranking sets one, otherwise the median of its lists". Penalty 18: replace "could bring it near the median" with "could bring it near the count where the voter penalty starts". Nothing else in either entry changes.

- [ ] **Step 5: Run** `bin/rails test test/lib/services/agent_prompts_test.rb test/lib/services/penalties` → PASS.

- [ ] **Step 6: Update `docs/features/list-audits.md`:** where it describes the shared research rules (around line 89), one sentence that the voter-count line follows the ranking's rule (fixed number or median) through `AgentPrompts.voter_rule_sentence`.

- [ ] **Step 7: Commit** — "Audit prompts and guidance state the ranking's own voter-count rule".

---

### Task 7: Public rankings page, launch todo and the full check

**Files:**
- Modify: `web-app/app/lib/services/ranking_configuration/explainer_data.rb`
- Modify: `web-app/app/components/rankings/configuration_facts_component.rb` and `.html.erb`
- Modify: `web-app/app/components/rankings/page_component.html.erb` (~line 187)
- Modify: `web-app/app/components/rankings/penalty_table_component.rb` (`INTROS["voter_participation"]`)
- Modify: `web-app/lib/tasks/penalties.rake` (`Penalties::Backfill::ENTRIES[13]`)
- Modify: `docs/launch-todo.md` (section 4, step 12, new sub-step 7 after "6. Penalty 10 at half or more")
- Test: `web-app/test/lib/services/ranking_configuration/explainer_data_test.rb`, `web-app/test/components/rankings/configuration_facts_component_test.rb`

**Interfaces:**
- Consumes: `voter_count_rule` (Task 1).
- Produces: `ExplainerData::Data#voter_count_rules` (`{configuration => VoterCountRule}`) replacing `median_voter_counts`; `Rankings::ConfigurationFactsComponent.new(configurations:, median_list_counts:, voter_count_rules:)`.

- [ ] **Step 1: Write the failing tests**

Facts component — change the helper's keyword to `voter_count_rules:` (default `configurations.index_with { RankingConfiguration::VoterCountRule.new(fixed: false, full_credit: 24, exponent: nil) }`), and replace the "typical voter count" test with:

```ruby
test "shows the fixed full-credit number, or the median labelled as one, without querying" do
  books = ranking_configurations(:books_global)
  albums = ranking_configurations(:music_albums_global)
  [books, albums].each { |c| c.expects(:median_voter_count).never; c.expects(:voter_count_rule).never }
  rule = RankingConfiguration::VoterCountRule

  render_component(configurations: [books, albums], voter_count_rules: {
    books => rule.new(fixed: true, full_credit: 100, exponent: 1.5),
    albums => rule.new(fixed: false, full_credit: 20.0, exponent: nil)
  })

  row = page.find("tr", text: "Voters needed for full credit")
  assert_text(row, "100")
  assert_text(row, "20.0 (median of its lists)")
  assert_no_text "Typical voters per list"
end

test "shows not recorded when a median ranking has no counted lists" do
  render_component(configurations: [@configuration], voter_count_rules: {
    @configuration => RankingConfiguration::VoterCountRule.new(fixed: false, full_credit: nil, exponent: nil)
  })
  assert_text(page.find("tr", text: "Voters needed for full credit"), "not recorded")
end
```

ExplainerData — replace "median_voter_counts is gathered per configuration…" with the same assertion on `result.data.voter_count_rules` (each value is a `VoterCountRule`; a configuration with `voter_count_full_credit: 100` yields `fixed?` true and `full_credit` 100).

- [ ] **Step 2: Run, expect failure** — both files.

- [ ] **Step 3: Implement.** `ExplainerData`: `voter_count_rules` = `configurations.index_with(&:voter_count_rule)` in place of `median_voter_counts` (struct member, `build_data`, method). Component: take `voter_count_rules:`, row label "Voters needed for full credit", cell = `number_with_delimiter(N)` when fixed, `"<median> (median of its lists)"` when a median exists, else "not recorded". Update the component's header comment and `page_component.html.erb`.

- [ ] **Step 4: Reword the two public sentences** (exact text):
  - `ENTRIES[13][:description]`: "Applied automatically when few people voted. The fewer the voters, the larger the reduction. A poll of five is far easier to skew than a poll of five hundred."
  - In `INTROS["voter_participation"]`, replace "Where a list publishes its turnout we compare it against the typical list in our collection and reduce weight as it falls below that." with "Where a list publishes its turnout we reduce its weight the fewer people voted." Leave the sentences before and after it.

- [ ] **Step 5: Add launch-todo §4 step 12 sub-step 7, "Voter-count full-credit number",** in the style of sub-steps 1–6, with the spec's production steps: after deploy run `bin/rails penalties:load_guidance OVERWRITE=1` (empty `mismatched` and `missing`); edit penalty 13's public description **by hand in the admin** to the Step 4 sentence (not `penalties:backfill`, which would overwrite descriptions edited in the admin since it last ran); on the books primary ranking configuration set "Voters For Full Credit" to 100 and leave the exponent at 1.5 (or the value Shane settles on), save, Refresh Rankings; check list 28 stays at 100 and, at 1.5, list 196 goes 95 → 90, list 588 90 → 72, list 561 85 → 63; year configurations, music and games stay on the median unless set; the step is repeatable. Link the spec.

- [ ] **Step 6: Full check.** `bin/rails test` → green with no new warning lines; `bundle exec standardrb` → clean; `CI=1 bin/rails zeitwerk:check`; `git grep -n "median_voter_counts\|median_voters\|Typical voters per list" -- web-app/app web-app/config` → no matches.

- [ ] **Step 7: Commit** — "Rankings page shows each ranking's voter-count rule; launch todo covers the switch".
