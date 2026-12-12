# Crowd Voter-Penalty Waiver Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** On books lists with more than 1,000 voters, the "Unknown Names" (12) and "Estimated Count" (18) penalties cost nothing, and the list page's weight card says so.

**Architecture:** `Rankings::WeightCalculatorV1` skips the two penalties for crowd-sized books lists and records each skipped one under a new `calculated_weight_details["waived_penalties"]` key, never under `"penalties"`, so every existing reader of `"penalties"` stays correct. `Lists::WeightBreakdownComponent` renders a "Not charged" block from that key. The audit guidance and feature docs say the same thing, and `e2e:prepare` hands Playwright a list that shows the block.

**Tech Stack:** Rails 8, Minitest + Mocha, ViewComponent, daisyUI 5 / Tailwind 4, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-01-crowd-voter-penalty-waiver-design.md`

## Global Constraints

- Run Rails and yarn commands from `web-app/` (the worktree is `/home/shane/dev/the-greatest/.claude/worktrees/crowd-voter-penalty-waiver`).
- Threshold: **more than 1,000** voters (`number_of_voters > 1_000`). Exactly 1,000 is charged. Nil is charged.
- Books lists only: gate on `list.class.name.start_with?("Books::")`, the way the books temporal curve is gated. Music and games weights must not move.
- Only `voter_names_unknown` (penalty 12) and `voter_count_estimated` (penalty 18). Penalties 13 (voter-count curve) and 14 (`voter_count_unknown`) are untouched.
- Nothing in this work changes a list's flags or any penalty's `description`.
- No colour-only distinction in the UI (Shane is red-green colour blind). daisyUI 5 classes only (`test/lint/daisyui_v4_classes_test.rb` guards the removed v4 ones).
- No migrations. Before calling the work done: `bin/rails test` (no new warning lines) and `bundle exec standardrb`.
- Commit messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Never commit to `main`; never push without asking.

## Review Focus

1. A crowd list with `high_quality_source: true`: the 2/3 bonus must apply to what is still charged, so waived values never reach `quality_bonus.penalty_before` (test in Task 1).
2. Both flags true but only one penalty priced on the configuration (the books year rankings price 12 and not 18): only the priced one is waived, and the card's sentence names only that one (tests in Tasks 1 and 2).
3. Details computed before this deploy have no `"waived_penalties"` key: the card renders exactly as today until the next Refresh Rankings (test in Task 2).
4. A list whose only entries are waived: the card says "Nothing lowers it" and still offers "See how this was worked out" (test in Task 2).
5. The public API's `penalties` on `get_list` (`Services::Lists::PenaltiesInEffect`) must not list a waived penalty as one that lowered the weight (test in Task 1).

---

### Task 1: Calculator waives the two penalties for crowd-sized books lists

**Files:**
- Modify: `web-app/app/lib/rankings/weight_calculator_v1.rb` (constant beside `BOOKS_FULL_COVERAGE_YEARS`; `calculate_weight`; `calculate_unknown_data_penalties_with_details`)
- Test: `web-app/test/lib/rankings/weight_calculator_v1_test.rb`
- Test: `web-app/test/lib/services/lists/penalties_in_effect_test.rb`

**Interfaces:**
- Produces: `Rankings::WeightCalculatorV1::BOOKS_CROWD_VOTER_THRESHOLD = 1_000`.
- Produces: every new calculation writes `calculated_weight_details["waived_penalties"]`, an Array (empty when nothing was waived) of Hashes with string keys:
  `"penalty_id"`, `"penalty_name"`, `"penalty_class"`, `"penalty_application_id"` (from `find_penalty_details_by_dynamic_type`), `"dynamic_type"` (`"voter_names_unknown"` or `"voter_count_estimated"`), `"would_have_cost"` (Numeric, the application value), `"reason"` (`"crowd_voter_count"`), `"voter_count"` (Integer), `"threshold"` (`1000`).

- [ ] **Step 1: Write the failing calculator tests**

Add a helper and six tests at the end of `WeightCalculatorV1Test`:

```ruby
# --- crowd waiver ----------------------------------------------------------

def crowd_ranked_list(voters:, names_unknown: true, estimated: true, names_value: 5, estimated_value: 5,
  list_class: Books::List, config_class: Books::RankingConfiguration, high_quality_source: false)
  config = config_class.create!(name: "Crowd #{SecureRandom.hex(4)}", global: true, min_list_weight: 1)
  {voter_names_unknown: names_value, voter_count_estimated: estimated_value}.each do |type, value|
    penalty = Global::Penalty.create!(name: "#{type} #{SecureRandom.hex(4)}", dynamic_type: type)
    PenaltyApplication.create!(penalty: penalty, ranking_configuration: config, value: value)
  end
  list = list_class.create!(name: "Crowd #{SecureRandom.hex(4)}", status: :approved, number_of_voters: voters,
    voter_names_unknown: names_unknown, voter_count_estimated: estimated, high_quality_source: high_quality_source)
  RankedList.create!(list: list, ranking_configuration: config)
end

def waived_types(ranked_list)
  ranked_list.reload.calculated_weight_details["waived_penalties"].map { |entry| entry["dynamic_type"] }.sort
end

test "a books list above the crowd threshold pays neither unknown names nor estimated count" do
  ranked = crowd_ranked_list(voters: 1_001)

  assert_equal 100, WeightCalculatorV1.new(ranked).call
  details = ranked.reload.calculated_weight_details
  assert_empty details["penalties"].select { |p| %w[voter_names_unknown voter_count_estimated].include?(p["dynamic_type"]) }
  assert_equal %w[voter_count_estimated voter_names_unknown], waived_types(ranked)
  entry = details["waived_penalties"].first
  assert_equal [5, "crowd_voter_count", 1_001, 1_000], entry.values_at("would_have_cost", "reason", "voter_count", "threshold")
  assert entry["penalty_id"].present?
  assert_equal 0, details.dig("penalty_summary", "total_attribute_penalties")
end

test "waives each flag on its own" do
  names_only = crowd_ranked_list(voters: 750_000, estimated: false)
  count_only = crowd_ranked_list(voters: 750_000, names_unknown: false)

  assert_equal 100, WeightCalculatorV1.new(names_only).call
  assert_equal 100, WeightCalculatorV1.new(count_only).call
  assert_equal %w[voter_names_unknown], waived_types(names_only)
  assert_equal %w[voter_count_estimated], waived_types(count_only)
end

test "charges both at exactly the threshold and when the count is unknown" do
  [1_000, nil].each do |voters|
    ranked = crowd_ranked_list(voters: voters)

    assert_equal 90, WeightCalculatorV1.new(ranked).call, "voters #{voters.inspect}"
    assert_equal [], ranked.reload.calculated_weight_details["waived_penalties"], "voters #{voters.inspect}"
  end
end

test "records no waiver for a penalty that costs nothing on the configuration" do
  ranked = crowd_ranked_list(voters: 5_000, names_value: 0)

  assert_equal 100, WeightCalculatorV1.new(ranked).call
  assert_equal %w[voter_count_estimated], waived_types(ranked)
end

test "keeps charging music lists above the threshold" do
  ranked = crowd_ranked_list(voters: 5_000, list_class: Music::Albums::List, config_class: Music::Albums::RankingConfiguration)

  assert_equal 90, WeightCalculatorV1.new(ranked).call
  assert_equal [], ranked.reload.calculated_weight_details["waived_penalties"]
end

test "the quality bonus sees only what is still charged" do
  ranked = crowd_ranked_list(voters: 5_000, high_quality_source: true)

  assert_equal 100, WeightCalculatorV1.new(ranked).call
  assert_equal 0, ranked.reload.calculated_weight_details.dig("quality_bonus", "penalty_before")
end
```

- [ ] **Step 2: Add the `PenaltiesInEffect` guard test**

In `PenaltiesInEffectTest`:

```ruby
test "ignores penalties the calculator waived" do
  a = penalties(:global_penalty)
  b = penalties(:cross_media_penalty)
  ranked_list = RankedList.new(calculated_weight_details: {
    "penalties" => [{"penalty_id" => a.id}],
    "waived_penalties" => [{"penalty_id" => b.id}]
  })

  assert_equal [a], PenaltiesInEffect.call(ranked_list)
end
```

This one passes before and after the change. It guards the public API against a later refactor that reads both keys.

- [ ] **Step 3: Run the tests and see the calculator ones fail**

Run: `bin/rails test test/lib/rankings/weight_calculator_v1_test.rb test/lib/services/lists/penalties_in_effect_test.rb`
Expected: the six crowd tests FAIL (weight 90 not 100, or `nil` from `"waived_penalties"`); the guard test passes.

- [ ] **Step 4: Implement the waiver in `weight_calculator_v1.rb`**

- `BOOKS_CROWD_VOTER_THRESHOLD = 1_000`, with a comment giving the reason: above it, no error in an estimate can reach the median, and a roster of names would not change how far a crowd is trusted (spec "Why").
- `calculate_weight` initialises `"waived_penalties" => []` in `details`.
- In `calculate_unknown_data_penalties_with_details`, the `voter_names_unknown` and `voter_count_estimated` branches: when the value is above 0 and `crowd_waiver?` is true, append a waived entry (shape in Interfaces) to `details["waived_penalties"]` and add nothing to the total; otherwise behave exactly as today. The `voter_count_unknown` branch is unchanged.
- Private `crowd_waiver? -> Boolean`: books list, `number_of_voters` present and above the threshold.
- Do not touch the unused non-details path (`calculate_total_penalty_percentage`, `calculate_unknown_data_penalties` and the rest). Nothing calls it.

- [ ] **Step 5: Run the tests and see them pass**

Run: `bin/rails test test/lib/rankings/ test/lib/services/lists/penalties_in_effect_test.rb`
Expected: PASS, no new warning lines.

- [ ] **Step 6: Lint and commit**

```bash
bundle exec standardrb app/lib/rankings/weight_calculator_v1.rb test/lib/rankings/weight_calculator_v1_test.rb test/lib/services/lists/penalties_in_effect_test.rb
git add app/lib/rankings/weight_calculator_v1.rb test/lib/rankings/weight_calculator_v1_test.rb test/lib/services/lists/penalties_in_effect_test.rb
git commit -m "Waive unknown-names and estimated-count penalties on books lists above 1,000 voters"
```

---

### Task 2: The weight card shows what was not charged

**Files:**
- Modify: `web-app/app/components/lists/weight_breakdown_component.rb`
- Modify: `web-app/app/components/lists/weight_breakdown_component.html.erb`
- Test: `web-app/test/components/lists/weight_breakdown_component_test.rb`

**Interfaces:**
- Consumes: `calculated_weight_details["waived_penalties"]` entries from Task 1 (`"penalty_name"`, `"dynamic_type"`, `"threshold"`).
- Produces: nothing other tasks call. The Playwright test in Task 4 looks for the text "Not charged" and the sentence below.

Copy, exact. Heading: `Not charged`. Each waived penalty is a row: its `penalty_name`, and `0%` in the value column. Then one sentence, with `<N>` being the entry's `"threshold"` through `number_with_delimiter` (so `1,000`):

| Waived | Sentence |
|---|---|
| both | `More than <N> people voted, so we don't charge for not knowing their names or their exact number. Those checks are there for small panels, where a few voters either way matters.` |
| `voter_names_unknown` only | `More than <N> people voted, so we don't charge for not knowing their names. Those checks are there for small panels, where a few voters either way matters.` |
| `voter_count_estimated` only | `More than <N> people voted, so we don't charge for not knowing their exact number. Those checks are there for small panels, where a few voters either way matters.` |

- [ ] **Step 1: Write the failing component tests**

Add a `waived(*types)` helper that builds entries such as `{"penalty_name" => "Voters: Unknown Names", "dynamic_type" => "voter_names_unknown", "threshold" => 1000}` and `{"penalty_name" => "Voters: Estimated Count", "dynamic_type" => "voter_count_estimated", "threshold" => 1000}`, then:

```ruby
test "lists waived penalties under Not charged with the reason" do
  details = full_details.merge("waived_penalties" => waived(:voter_names_unknown, :voter_count_estimated))

  render_inline(Lists::WeightBreakdownComponent.new(ranked_list: ranked_list_with(details)))

  assert_selector "*", text: "Not charged", visible: :all
  assert_selector "dt", text: "Voters: Estimated Count", visible: :all
  assert_selector "dd", exact_text: "0%", visible: :all
  assert_selector "p", text: "More than 1,000 people voted, so we don't charge for not knowing their names or their exact number.", visible: :all
end

test "the reason names only what was waived" do
  {voter_names_unknown: "their names.", voter_count_estimated: "their exact number."}.each do |type, ending|
    details = full_details.merge("waived_penalties" => waived(type))

    render_inline(Lists::WeightBreakdownComponent.new(ranked_list: ranked_list_with(details)))

    assert_selector "p", text: "for not knowing #{ending}", visible: :all
    assert_no_selector "p", text: "names or their exact number", visible: :all
  end
end

test "waived penalties do not count as things that lower the weight" do
  details = full_details.merge("waived_penalties" => waived(:voter_names_unknown, :voter_count_estimated))

  render_inline(Lists::WeightBreakdownComponent.new(ranked_list: ranked_list_with(details)))

  assert_text "3 things lower it"
end

test "a list with only waived penalties still has something to open" do
  details = full_details.merge("penalties" => [], "waived_penalties" => waived(:voter_names_unknown))

  render_inline(Lists::WeightBreakdownComponent.new(ranked_list: ranked_list_with(details)))

  assert_text "Nothing lowers it"
  assert_selector "details > summary", text: "See how this was worked out"
  assert_selector "*", text: "Not charged", visible: :all
end

test "details without waivers show no Not charged block" do
  [full_details, full_details.merge("waived_penalties" => [])].each do |details|
    render_inline(Lists::WeightBreakdownComponent.new(ranked_list: ranked_list_with(details)))

    assert_no_selector "*", text: "Not charged", visible: :all
  end
end
```

The existing test "no penalties: says nothing lowers it and has nothing to open" must still pass unchanged.

- [ ] **Step 2: Run the tests and see them fail**

Run: `bin/rails test test/components/lists/weight_breakdown_component_test.rb`
Expected: the five new tests FAIL (no "Not charged" in the output); the existing ones pass.

- [ ] **Step 3: Implement the component**

- Private `waived_penalties -> Array` (`details["waived_penalties"] || []`), and a private method returning the sentence for the waived set (table above).
- Template: the disclosure renders when `penalties.any? || waived_penalties.any?`. The "Not charged" block goes inside `collapse-content`, after the existing `<dl>`, only when `waived_penalties.any?`: a short heading line, a `<dl>` with the same row markup as the penalty rows (name in `dt`, `0%` in `dd`), then the sentence in a `<p>`. The heading is not inside `<summary>`. Set it apart by spacing and a top border, not by colour.
- `penalty_count_line` keeps counting `penalties` only.

- [ ] **Step 4: Run the tests and see them pass**

Run: `bin/rails test test/components/lists/ test/lint/daisyui_v4_classes_test.rb`
Expected: PASS.

- [ ] **Step 5: Lint and commit**

```bash
bundle exec standardrb app/components/lists/weight_breakdown_component.rb test/components/lists/weight_breakdown_component_test.rb
git add app/components/lists/weight_breakdown_component.rb app/components/lists/weight_breakdown_component.html.erb test/components/lists/weight_breakdown_component_test.rb
git commit -m "List weight card: show the penalties a crowd list was not charged, and why"
```

---

### Task 3: Audit guidance and feature docs

**Files:**
- Modify: `web-app/config/penalties/guidance.yml` (entries `id: 12` and `id: 18`)
- Test: `web-app/test/config/penalty_guidance_file_test.rb`
- Modify: `docs/features/list-audits.md` (the "Guidance changes" bullet list under "Burden of proof")
- Modify: `docs/features/rankings.md` ("Penalty guidance and null curves (books)")

**Interfaces:**
- Consumes: the threshold and behaviour from Task 1.

Sentences to append, exact (the backticks are part of the text, as in the other guidance entries):

```text
12: On books it costs nothing when `number_of_voters` is above 1,000: at that size, names would not change how far we trust the list. Still set it when it is true.
18: On books it costs nothing when `number_of_voters` is above 1,000: no error in an estimate that large could bring it near the median. Still set it when it is true.
```

- [ ] **Step 1: Write the failing test**

```ruby
test "12 and 18 say they cost nothing on books above 1,000 voters, and the flag is still set" do
  by_id = @entries.index_by { |entry| entry["id"] }

  [12, 18].each do |id|
    assert_includes by_id[id]["guidance"], "is above 1,000", "penalty #{id}"
    assert_includes by_id[id]["guidance"], "Still set it when it is true.", "penalty #{id}"
  end
end
```

- [ ] **Step 2: Run it and see it fail**

Run: `bin/rails test test/config/penalty_guidance_file_test.rb`
Expected: the new test FAILS.

- [ ] **Step 3: Append the two sentences to `guidance.yml`**

Keep each entry's single-quoted style; the file must still parse (the first test in the file checks it).

- [ ] **Step 4: Run the guidance and rake tests and see them pass**

Run: `bin/rails test test/config/penalty_guidance_file_test.rb test/lib/tasks/penalties_rake_test.rb`
Expected: PASS.

- [ ] **Step 5: Update the two feature docs**

- `list-audits.md`: a bullet in the guidance-changes list for **12** and **18** (2026-12-01): on books they cost nothing above 1,000 voters (`Rankings::WeightCalculatorV1::BOOKS_CROWD_VOTER_THRESHOLD`), the auditor still sets the flags when true, the weight card lists them under "Not charged", and the reason (the reader's point: estimates that large cannot reach the median, and names do not change trust in a crowd). Mention that the public descriptions were left alone because music and games share them and keep charging both.
- `rankings.md`: one bullet in "Penalty guidance and null curves (books)" stating the rule and the `"waived_penalties"` key in `calculated_weight_details`.

- [ ] **Step 6: Commit**

```bash
git add config/penalties/guidance.yml test/config/penalty_guidance_file_test.rb ../docs/features/list-audits.md ../docs/features/rankings.md
git commit -m "Audit guidance and docs: unknown names and estimated count cost nothing above 1,000 voters on books"
```

---

### Task 4: E2E — the books list page shows the block

**Files:**
- Modify: `web-app/app/lib/services/e2e/prepare.rb`
- Test: `web-app/test/lib/services/e2e/prepare_test.rb`
- Modify: `web-app/e2e/support/seed.ts` (`SeedManifest`)
- Modify: `web-app/e2e/tests/books/lists.spec.ts` ("Books list detail")

**Interfaces:**
- Consumes: `Rankings::WeightCalculatorV1::BOOKS_CROWD_VOTER_THRESHOLD`, the `"waived_penalties"` key (Task 1), and the card copy (Task 2).
- Produces: `Prepare#call`'s manifest (and `result.data`) gains `crowd_waiver_list_id` (Integer or nil). `SeedManifest` gains `crowd_waiver_list_id: number | null`.

Behaviour, decided: dev data only shows a waiver once a crowd list's weight is recalculated with the new code. Prepare finds the candidates: ranked lists on `::Books::RankingConfiguration.default_primary` whose list is `active`, has `number_of_voters` above the threshold, and has `voter_names_unknown` or `voter_count_estimated` true, ordered by list id. If one already records waivers, prepare uses it and recalculates nothing. Otherwise it recalculates the first candidate with `Rankings::WeightCalculator.for_ranked_list(ranked_list).call` (the code a Refresh Rankings runs, for one list's weight only) and uses it if waivers now appear. Otherwise the id is nil. It logs which list it used and whether it recalculated. A nil id does not fail prepare: only the one Playwright test depends on it, and that test fails with a clear message.

- [ ] **Step 1: Write the failing prepare tests**

Use `ranking_configurations(:books_global)` (the fixture books primary). No fixture list has more than 1,000 voters.

```ruby
def crowd_list(details: nil)
  list = Books::List.create!(name: "Crowd #{SecureRandom.hex(4)}", status: :active, number_of_voters: 5_000, voter_names_unknown: true)
  ranked = RankedList.create!(list: list, ranking_configuration: ranking_configurations(:books_global), calculated_weight_details: details)
  [list, ranked]
end

test "names a crowd list whose weight already records a waiver, without recalculating" do
  list, _ranked = crowd_list(details: {"waived_penalties" => [{"dynamic_type" => "voter_names_unknown"}]})
  ::Rankings::WeightCalculator.expects(:for_ranked_list).never

  result = prepare

  assert result.success?, result.errors.inspect
  assert_equal list.id, JSON.parse(File.read(@manifest_path))["crowd_waiver_list_id"]
end

test "recalculates a crowd list that records no waiver yet" do
  penalty = Global::Penalty.create!(name: "Names #{SecureRandom.hex(4)}", dynamic_type: :voter_names_unknown)
  PenaltyApplication.create!(penalty: penalty, ranking_configuration: ranking_configurations(:books_global), value: 5)
  list, ranked = crowd_list

  result = prepare

  assert_equal list.id, result.data[:crowd_waiver_list_id]
  assert ranked.reload.calculated_weight_details["waived_penalties"].present?
end

test "reports no crowd list when none qualifies, and still succeeds" do
  result = prepare

  assert result.success?, result.errors.inspect
  assert_nil JSON.parse(File.read(@manifest_path))["crowd_waiver_list_id"]
end
```

- [ ] **Step 2: Run them and see them fail**

Run: `bin/rails test test/lib/services/e2e/prepare_test.rb`
Expected: the three new tests FAIL (no `crowd_waiver_list_id` key); the others pass.

- [ ] **Step 3: Implement in `prepare.rb`**

A private `crowd_waiver_list_id -> Integer | nil` with the behaviour above, called from `call` before the manifest is written, and its result passed to `write_manifest`, which adds `crowd_waiver_list_id:`.

- [ ] **Step 4: Run the prepare tests and see them pass**

Run: `bin/rails test test/lib/services/e2e/prepare_test.rb`
Expected: PASS.

- [ ] **Step 5: Add the Playwright test**

In `e2e/support/seed.ts` add `crowd_waiver_list_id: number | null;` to `SeedManifest`. In `e2e/tests/books/lists.spec.ts`, import `seed` from `../../support/seed` and add to "Books list detail":

```ts
test('a crowd list explains the penalties it was not charged', async ({ page }) => {
  const id = seed().crowd_waiver_list_id;
  if (id == null) {
    throw new Error('e2e:prepare found no active books list with more than 1,000 voters and an unknown-names or estimated-count flag');
  }

  await page.goto(`/lists/${id}`);
  await page.getByText('See how this was worked out').click();

  await expect(page.getByText('Not charged', { exact: true })).toBeVisible();
  await expect(page.getByText(/^More than 1,000 people voted/)).toBeVisible();
});
```

- [ ] **Step 6: Run the books lists E2E against this worktree's server**

```bash
yarn build:all
pid=$(ss -ltnpH 'sport = :3000' | grep -oP 'pid=\K[0-9]+' | head -1)
[ -n "$pid" ] && readlink /proc/$pid/cwd || echo "port 3000 is free"
```

If another checkout holds port 3000, stop and tell Shane; do not kill it or use another port. If it is free, start `bin/rails server` from this worktree's `web-app/` in the background, then:

Run: `yarn test:e2e e2e/tests/books/lists.spec.ts`
Expected: all tests in the file PASS. Note: the seed project will recalculate one crowd list's weight in the shared dev database the first time (see Behaviour above). Stop the server afterwards.

- [ ] **Step 7: Full suite, lint, commit**

Run: `bin/rails test` then `bundle exec standardrb`
Expected: green, no new warning lines, no offences.

```bash
git add app/lib/services/e2e/prepare.rb test/lib/services/e2e/prepare_test.rb e2e/support/seed.ts e2e/tests/books/lists.spec.ts
git commit -m "E2E: a crowd books list shows its Not charged penalties"
```
