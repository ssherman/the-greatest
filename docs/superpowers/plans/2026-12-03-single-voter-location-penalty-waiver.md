# Single-voter location-penalty waiver Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** On books lists chosen by one person, penalty 8 ("Voters: are mostly from a single country/location") costs nothing, and the list page says so.

**Architecture:** A second waiver beside the crowd waiver in `Rankings::WeightCalculatorV1`: the static-penalty loop skips penalty 8 on a books list with `number_of_voters <= 1` and records it under `calculated_weight_details["waived_penalties"]` with reason `"single_voter"`. The list weight card picks its "Not charged" sentence by reason. Guidance, docs, launch todo and an E2E check follow the crowd waiver's pattern.

**Tech Stack:** Rails 8, Minitest + Mocha, ViewComponent, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-03-single-voter-location-penalty-waiver-design.md` (read it first). The precedent it copies: `docs/superpowers/specs/2026-12-01-crowd-voter-penalty-waiver-design.md` and commit `9259ee4b2`.

## Global Constraints

- Books only. Gate on `list.class.name.start_with?("Books::")`, like `crowd_waiver?`. Music and games keep charging 8.
- One voter means `list.number_of_voters.present? && list.number_of_voters <= 1`, the same test the voter-count curve uses for its maximum. Nil is not waived.
- Penalty 8 is identified by id, through one constant: `BOOKS_SINGLE_VOTER_LOCATION_PENALTY_ID = 8` in `WeightCalculatorV1`. Nothing else hardcodes 8.
- Waived penalties go under `"waived_penalties"`, never `"penalties"`. A penalty is recorded as waived only when its value on the configuration is above 0.
- Do not touch the unused non-details path (`calculate_static_penalties` and friends).
- The public description of penalty 8 does not change (global penalty, shown on every site).
- Card copy, verbatim: "One person chose this list, which already costs the most the voter-count penalty can charge. One person always comes from one country, so we don't charge for that again."
- No colour to distinguish anything (Shane is red-green colour blind). The existing block already uses border and placement.
- Run Rails commands from `web-app/`. Lint is `bundle exec standardrb`, not rubocop. No brakeman.
- Never commit to `main`. This branch is `worktree-single-voter-location-waiver`. Do not push or open a PR without asking Shane.

## Review Focus

- A one-voter list whose configuration has no application for 8, or a value of 0 → nothing charged, nothing recorded as waived (Task 1 test).
- A one-voter list with other static penalties (3, 43) → those are still charged; only 8 is waived (Task 1 test).
- The 2024 and 2025 year rankings charge 20 for 8, not 5 → `would_have_cost` is that configuration's value (Task 1 test uses 20).
- `high_quality_source` on a one-voter list → the 2/3 bonus applies only to what is still charged (Task 1 test).
- Old waived entries written by the crowd waiver have no reason the component recognises as single-voter → they keep the crowd sentence (Task 2 test).

---

### Task 1: Calculator waiver

**Files:**
- Modify: `web-app/app/lib/rankings/weight_calculator_v1.rb` (constant beside `BOOKS_CROWD_VOTER_THRESHOLD`; `calculate_static_penalties_with_details`; new private helpers beside `crowd_waiver?`)
- Modify: `docs/features/rankings.md` (one bullet after the crowd-waiver bullet, "Penalty guidance and null curves (books)")
- Test: `web-app/test/lib/rankings/weight_calculator_v1_test.rb` (new section after "crowd waiver")

**Interfaces:**
- Produces: `Rankings::WeightCalculatorV1::BOOKS_SINGLE_VOTER_LOCATION_PENALTY_ID` (Integer, 8), used by Task 4.
- Produces, in `calculated_weight_details["waived_penalties"]`, one entry per waived 8:
  `{"source" => "static", "penalty_id", "penalty_name", "penalty_class", "list_penalty_id", "penalty_application_id", "would_have_cost" => <value>, "reason" => "single_voter", "voter_count" => <list.number_of_voters>}`.
  No `"dynamic_type"` and no `"threshold"` key. Task 2 reads `"reason"`, Task 4 reads the key's presence.

- [ ] **Step 0: Prepare this worktree's test database**

Run: `cd web-app && bin/rails db:test:prepare`
Expected: exits 0.

- [ ] **Step 1: Write the failing tests**

Add a section `# --- single-voter location waiver ---` after the crowd tests. Helper:

```ruby
def single_voter_ranked_list(voters:, value: 5, list_class: Books::List,
  config_class: Books::RankingConfiguration, high_quality_source: false, other_value: nil)
  config = config_class.create!(name: "Single #{SecureRandom.hex(4)}", global: true, min_list_weight: 1)
  # find_or_create: two tests call this twice, and id 8 can exist only once.
  location = Global::Penalty.find_or_create_by!(id: WeightCalculatorV1::BOOKS_SINGLE_VOTER_LOCATION_PENALTY_ID) do |penalty|
    penalty.name = "Voters: are mostly from a single country/location"
  end
  PenaltyApplication.create!(penalty: location, ranking_configuration: config, value: value) unless value.nil?
  list = list_class.create!(name: "Single #{SecureRandom.hex(4)}", status: :approved,
    number_of_voters: voters, high_quality_source: high_quality_source)
  ListPenalty.create!(list: list, penalty: location)
  if other_value
    other = Global::Penalty.create!(name: "Other static #{SecureRandom.hex(4)}")
    PenaltyApplication.create!(penalty: other, ranking_configuration: config, value: other_value)
    ListPenalty.create!(list: list, penalty: other)
  end
  RankedList.create!(list: list, ranking_configuration: config)
end
```

The configuration carries no voter-count penalty, so 8 is the only thing that can cost anything (keeps the arithmetic obvious). Fixture ids are hashed and the pk sequence is reset above them, so creating id 8 does not collide.

Tests (names and assertions):

- `"a books list with one voter is not charged the single-country penalty"`: `voters: 1, value: 20` → `call` returns 100; `details["penalties"]` has no entry with that penalty id; `details["waived_penalties"].size == 1`; entry `values_at("source", "would_have_cost", "reason", "voter_count")` == `["static", 20, "single_voter", 1]`; `entry["list_penalty_id"].present?`; `details.dig("penalty_summary", "total_static_penalties") == 0`.
- `"charges the single-country penalty at two voters and when the count is unknown"`: for `[2, nil]` → `call` returns 95 (value 5) and `waived_penalties == []`, with the voters in the message.
- `"records no waiver when the single-country penalty costs nothing on the configuration"`: `[0, nil].each` value → `call` returns 100, `waived_penalties == []`.
- `"still charges other static penalties on a one-voter list"`: `voters: 1, other_value: 10` → `call` returns 90; exactly one entry in `"penalties"` (the other) and one in `"waived_penalties"`.
- `"keeps charging the single-country penalty on a one-voter music list"`: `list_class: Music::Albums::List, config_class: Music::Albums::RankingConfiguration, voters: 1` → `call` returns 95, `waived_penalties == []`.
- `"the quality bonus does not see the waived single-country penalty"`: `voters: 1, high_quality_source: true` → `call` returns 100, `details.dig("quality_bonus", "penalty_before") == 0`.

- [ ] **Step 2: Run them and watch them fail**

Run: `cd web-app && bin/rails test test/lib/rankings/weight_calculator_v1_test.rb -n "/single-country|single_country|one-voter/"`
Expected: FAIL (NameError for the missing constant).

- [ ] **Step 3: Implement**

In `weight_calculator_v1.rb`:

- `BOOKS_SINGLE_VOTER_LOCATION_PENALTY_ID = 8`, with a comment in the style of the crowd constant: one person always comes from one country, and the voter-count curve already charges its maximum at one voter; penalties have no stable key but the id, and `penalties:load_guidance` reports any id whose name stops matching; spec path.
- `single_voter_waiver?(penalty) -> Boolean`: books list class, `penalty.id == BOOKS_SINGLE_VOTER_LOCATION_PENALTY_ID`, `number_of_voters` present and `<= 1`.
- `record_single_voter_waiver(details, penalty, list_penalty, penalty_application, would_have_cost)`: appends the entry shape from the Interfaces block.
- In `calculate_static_penalties_with_details`, after `penalty_value` is known: if `penalty_value > 0 && single_voter_waiver?(penalty)`, record the waiver and `next` before adding to `total_penalty` or `details["penalties"]`.

- [ ] **Step 4: Run the calculator tests**

Run: `cd web-app && bin/rails test test/lib/rankings/weight_calculator_v1_test.rb`
Expected: all pass, including the crowd tests.

- [ ] **Step 5: Document**

In `docs/features/rankings.md`, after the crowd bullet: a books list with one voter (`number_of_voters` 1 or less) pays nothing for penalty 8 (`WeightCalculatorV1::BOOKS_SINGLE_VOTER_LOCATION_PENALTY_ID`), because the voter-count curve already charges its maximum there and one person always comes from one country; recorded under `"waived_penalties"` with reason `single_voter`; shown under "Not charged"; music and games keep charging it; spec path.

- [ ] **Step 6: Lint and commit**

Run: `cd web-app && bundle exec standardrb app/lib/rankings/weight_calculator_v1.rb test/lib/rankings/weight_calculator_v1_test.rb`
Expected: no offenses.

```bash
git add web-app/app/lib/rankings/weight_calculator_v1.rb web-app/test/lib/rankings/weight_calculator_v1_test.rb docs/features/rankings.md
git commit -m "Books: don't charge penalty 8 on single-voter lists"
```

(Every commit message ends with the `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>` trailer.)

---

### Task 2: The weight card's sentence

**Files:**
- Modify: `web-app/app/components/lists/weight_breakdown_component.rb` (`waived_reason`, and the comment on `waived_penalties`, which today names only the crowd waiver)
- Test: `web-app/test/components/lists/weight_breakdown_component_test.rb` (after the crowd tests)

**Interfaces:**
- Consumes: the `"reason" => "single_voter"` entries from Task 1.
- The template does not change: it already renders every waived entry's `penalty_name` with 0% and one `waived_reason` paragraph.

- [ ] **Step 1: Write the failing tests**

Helper:

```ruby
def single_voter_waived
  [{"penalty_name" => "Voters: are mostly from a single country/location", "source" => "static",
    "reason" => "single_voter", "voter_count" => 1}]
end
```

- `"a single-voter waiver explains that one person chose the list"`: render with `full_details.merge("waived_penalties" => single_voter_waived)` → `assert_selector "dt", text: "Voters: are mostly from a single country/location", visible: :all`; `assert_selector "p", text: "One person chose this list", visible: :all`; `assert_no_selector "p", text: "people voted", visible: :all`.
- The existing crowd tests stay as they are. Their entries carry no `"reason"`, which pins the fallback: old entries keep the crowd sentence.

- [ ] **Step 2: Run it and watch it fail**

Run: `cd web-app && bin/rails test test/components/lists/weight_breakdown_component_test.rb`
Expected: the new test FAILS (it raises inside `waived_reason` on the missing threshold, or renders the crowd sentence).

- [ ] **Step 3: Implement**

`waived_reason` returns the verbatim card copy from Global Constraints when any waived entry's `"reason"` is `"single_voter"`, and otherwise the crowd sentence exactly as today. The two waivers cannot meet on one list (1 voter against more than 1,000).

- [ ] **Step 4: Run the component tests**

Run: `cd web-app && bin/rails test test/components/lists/weight_breakdown_component_test.rb test/lib/services/lists/penalties_in_effect_test.rb`
Expected: all pass. `PenaltiesInEffect` needs no change: its existing "ignores penalties the calculator waived" test covers any waived entry.

- [ ] **Step 5: Lint and commit**

```bash
cd web-app && bundle exec standardrb app/components/lists/weight_breakdown_component.rb test/components/lists/weight_breakdown_component_test.rb
git add web-app/app/components/lists/weight_breakdown_component.rb web-app/test/components/lists/weight_breakdown_component_test.rb
git commit -m "Books: the weight card explains a single-voter waiver"
```

---

### Task 3: Audit guidance, docs and launch todo

**Files:**
- Modify: `web-app/config/penalties/guidance.yml` (entry `id: 8`)
- Test: `web-app/test/config/penalty_guidance_file_test.rb`
- Modify: `docs/features/list-audits.md` (a dated **8** entry after the **12**/**18** entry)
- Modify: `docs/launch-todo.md` (sub-step 3 after "2. **Crowd voter-penalty waiver.**" under §4 step 12)

- [ ] **Step 1: Write the failing test**

`"8 says it costs nothing on books at one voter, and is still attached"`: `by_id[8]["guidance"]` includes `"when \`number_of_voters\` is 1"` and `"Still attach it when it is true"`.

- [ ] **Step 2: Run it and watch it fail**

Run: `cd web-app && bin/rails test test/config/penalty_guidance_file_test.rb`
Expected: the new test FAILS.

- [ ] **Step 3: Edit the guidance**

Append to 8's guidance (keep the existing text): "On books it costs nothing when `number_of_voters` is 1: the voter-count penalty (13) already charges one voter the most it can, and one person always lives in one country. Still attach it when it is true, so it starts to count if a later audit corrects the count to a panel." Keep the YAML single-quoted; double any apostrophe (`''`).

- [ ] **Step 4: Run the guidance test**

Run: `cd web-app && bin/rails test test/config/penalty_guidance_file_test.rb`
Expected: all pass (this also proves the YAML still parses).

- [ ] **Step 5: Docs and launch todo**

- `docs/features/list-audits.md`: "**8** (single country), 2026-12-03": costs nothing on books at one voter; why (one-voter lists already pay 85 through 13, and the audits had added 8 to 38 of 68 one-voter lists, which would have taken 29 of them from weight 5 to 0); the guidance still tells the auditor to attach it when true; the public description is unchanged because music and games still charge it; spec path.
- `docs/launch-todo.md`, new sub-step 3 "**Single-voter location waiver.**": after the branch deploys, run `bin/rails penalties:load_guidance OVERWRITE=1` (empty `mismatched` and `missing`), then Refresh Rankings. List 29 (*The Novel 100*) stays at 5 instead of dropping to 0, list 479 stays at 15, and both cards list penalty 8 under "Not charged". Nothing to re-audit. Spec path.

- [ ] **Step 6: Commit**

```bash
git add web-app/config/penalties/guidance.yml web-app/test/config/penalty_guidance_file_test.rb docs/features/list-audits.md docs/launch-todo.md
git commit -m "Books: penalty 8 guidance and launch step for the single-voter waiver"
```

---

### Task 4: E2E check on the list page

**Files:**
- Modify: `web-app/app/lib/services/e2e/prepare.rb` (`crowd_waiver_list_id`, `write_manifest`, the class comment about the one catalog write)
- Test: `web-app/test/lib/services/e2e/prepare_test.rb` (after the crowd-list tests)
- Modify: `web-app/e2e/support/seed.ts` (`SeedManifest`)
- Modify: `web-app/e2e/tests/books/lists.spec.ts` (after the crowd test)
- Modify: `docs/features/e2e-testing.md` (beside the `crowd_waiver_list_id` paragraph)

**Interfaces:**
- Consumes: `Rankings::WeightCalculatorV1::BOOKS_SINGLE_VOTER_LOCATION_PENALTY_ID` from Task 1.
- Produces: manifest key `single_voter_waiver_list_id` (Integer or null); `SeedManifest.single_voter_waiver_list_id: number | null`.

- [ ] **Step 1: Write the failing prepare tests**

Helper `single_voter_list(details: nil)`: an active `::Books::List` with `number_of_voters: 1`, a `ListPenalty` to the `Global::Penalty` with `id: ::Rankings::WeightCalculatorV1::BOOKS_SINGLE_VOTER_LOCATION_PENALTY_ID` (`find_or_create_by!`, as in Task 1), and a `RankedList` on `ranking_configurations(:books_global)` with the given details. Returns `[list, ranked, penalty]`.

- `"names a one-voter list whose weight already records a waiver, without recalculating"`: details `{"waived_penalties" => [{"reason" => "single_voter"}]}`; `::Rankings::WeightCalculator.expects(:for_ranked_list).never`; manifest's `single_voter_waiver_list_id` == list id.
- `"recalculates a one-voter list that records no waiver yet"`: give the penalty a `PenaltyApplication` of 5 on `books_global`; `result.data[:single_voter_waiver_list_id]` == list id and the ranked list's `waived_penalties` is present after reload.
- Extend `"reports no crowd list when none qualifies, and still succeeds"` to assert the manifest has the `single_voter_waiver_list_id` key with a nil value.

- [ ] **Step 2: Run them and watch them fail**

Run: `cd web-app && bin/rails test test/lib/services/e2e/prepare_test.rb`
Expected: the new tests FAIL.

- [ ] **Step 3: Implement**

- Extract the body of `crowd_waiver_list_id` below its candidate query into `waiver_list_id(list_ids, label) -> Integer or nil`: candidates on the books default primary, return the first that already records any waiver, else recalculate the first candidate and return it only if it now records one, logging `"#{label} list #{id} (...)"` as today. A candidate set filtered by voter count can only hold its own kind of waiver, so "any waived entry" is enough.
- `crowd_waiver_list_id` keeps its query and calls `waiver_list_id(list_ids, "crowd waiver")`.
- `single_voter_waiver_list_id`: active books lists with `number_of_voters <= 1` whose id is in `ListPenalty.where(penalty_id: BOOKS_SINGLE_VOTER_LOCATION_PENALTY_ID).select(:list_id)`; calls `waiver_list_id(list_ids, "single-voter waiver")`.
- `write_manifest(accounts, lists, ranking_id, waiver_list_ids)`, where `waiver_list_ids` is `{crowd_waiver_list_id: ..., single_voter_waiver_list_id: ...}` merged into the manifest hash; the call site builds it.
- Update the class comment: the one catalog write can now happen for either waiver list.

- [ ] **Step 4: Run the prepare tests**

Run: `cd web-app && bin/rails test test/lib/services/e2e/prepare_test.rb`
Expected: all pass.

- [ ] **Step 5: The Playwright test**

In `seed.ts`, add `single_voter_waiver_list_id: number | null;` with a one-line comment like the crowd one. In `lists.spec.ts`, add `'a one-voter list explains the location penalty it was not charged'`: throw a clear error when the id is null ("e2e:prepare found no active books list with one voter and penalty 8"); go to `/lists/${id}`; click "See how this was worked out"; expect `getByText('Not charged', { exact: true })` and `getByText(/^One person chose this list/)` to be visible.

- [ ] **Step 6: Run the E2E suite**

From `web-app/`: `yarn build:all`. Then confirm port 3000 is free or this worktree's:

```bash
pid=$(ss -ltnpH 'sport = :3000' | grep -oP 'pid=\K[0-9]+' | head -1)
[ -n "$pid" ] && readlink /proc/$pid/cwd || echo "port 3000 is free"
```

If another checkout holds it, stop and tell Shane. Do not kill it or use another port. Otherwise start `bin/rails server` from this worktree's `web-app/` in the background, then run `yarn test:e2e e2e/tests/books/lists.spec.ts`.
Expected: all tests in the file pass, including the crowd one. The prepare step may recalculate one one-voter list's weight in the shared dev database. That is expected and documented.

- [ ] **Step 7: Document and commit**

In `docs/features/e2e-testing.md`, after the crowd paragraph: the manifest's `single_voter_waiver_list_id` names an active books list with one voter and penalty 8 whose card shows "Not charged", recalculated in the same way when none records it yet; null when none qualifies; only `lists.spec.ts` needs it.

```bash
cd web-app && bundle exec standardrb app/lib/services/e2e/prepare.rb test/lib/services/e2e/prepare_test.rb
git add web-app/app/lib/services/e2e/prepare.rb web-app/test/lib/services/e2e/prepare_test.rb web-app/e2e/support/seed.ts web-app/e2e/tests/books/lists.spec.ts docs/features/e2e-testing.md
git commit -m "E2E: check the single-voter waiver on the books list page"
```

---

### Task 5: Whole-branch verification

- [ ] **Step 1: Full suite**

Run: `cd web-app && bin/rails test`
Expected: 0 failures, 0 errors, and no new warning lines (only `weighted_list_rank`'s position `puts` and npm/yarn during `test:prepare` are known).

- [ ] **Step 2: Lint**

Run: `cd web-app && bundle exec standardrb`
Expected: no offenses.

- [ ] **Step 3: Tell Shane the branch is ready and unpushed.** Do not push, open a PR or squash without asking.
