# Voter-count full-credit setting on ranking configurations

Date: 2026-12-05. Status: design, awaiting Shane's approval.

## Why

The voter-count penalty (penalty 13, "Voters: Voter Count") is one of the largest in the books
ranking: up to 85 of a list's 100 points. Today it is measured against the **median voter count of
the ranking's own lists**: a list above the median pays nothing, a list at or below it pays
`max × (1 − voters / median)²`, and one voter pays the maximum.

The Codex list audits found voter counts for many lists that had none, most of them small panels.
That pulled the books median from 24 to 17 and then to 16 (production, 2026-12-05). The result:

- 14 voters pay 1 point and anything above 16 pays nothing, so 211 of 621 active lists are treated
  as equally well attested.
- The best list in the ranking (list 28, the Norwegian Book Clubs' *Top 100 Works in World
  Literature*, 100 voters, no penalties, weight 100) is barely separated from lists with far
  smaller panels. Three lists sit at 95 with 39, 47 and 50 voters; the Booker's *Best Translated
  Fiction* sits at 90 with 19; seven lists sit at 85 with 15 to 28 voters. The only things between
  them and list 28 are 5 points for single-country voters and 10 for the Western canon.
- The 16 is partly an accident. `RankingConfiguration#median_voter_count` counts all 166 one-voter
  lists as a single entry; counted plainly the median would be 6.
- Every audit that edits one count moves the median and therefore every other list's weight.

Shane's intent: the gap between the best critic lists and the lower-tier ones should be wider, and
list 28 must not lose weight. He is not concerned about public polls (most lists above 1,000 voters
are public votes capped by penalty 10), so nothing changes for them.

Shane asked for this to be a setting on the ranking configuration, with the median still available,
editable in the admin, by members on their own rankings, and through the API.

## Goals

- A ranking configuration can name a fixed number of voters at which the voter-count penalty reaches
  zero ("full credit"), instead of using the median of its lists.
- With a fixed number, the penalty fades along a curve whose shape is a second setting, so Shane can
  tune it in the admin without a deploy.
- Leaving the number blank keeps today's rule exactly: same median, same formula, same results.
- Both settings are editable in the admin form, the member form, and the member API, and readable
  wherever the other ranking settings are shown.
- The audit prompts, the penalty guidance and the public explainer state the rule the ranking
  actually uses.

## Non-goals

- Public polls and crowds. Penalty 10, the 1,000-voter waiver for penalties 12 and 18, and the
  one-voter waiver for penalty 8 are untouched.
- Changing how the median is computed. The "all one-voter lists count once" rule stays as it is for
  rankings that keep the median.
- Changing existing member rankings. They keep the median until their owner changes it.
- A preview or comparison screen. Shane tunes the numbers in the admin and refreshes.
- A books-only rule in code. The setting is per ranking; no domain check is added.

## Anti-goals

- **Nothing may change at deploy.** No ranking's list weights move until someone sets a number on
  it. Music and games are live; their weights must be identical before and after the deploy.
- **A list at or above the full-credit number never pays the penalty.** With books set to 100,
  list 28 stays at 100.

## Approaches considered

**For the rule itself**

1. *A fixed full-credit number with a log-shaped curve* (chosen). Stable, explainable, and a list at
   or above the number can never lose weight.
2. *Keep the median but compute it differently* (plain median, a higher percentile). Still moves
   with every audit, cannot promise list 28 stays put, and a plain median (6) would make things
   worse.
3. *One curve stretched to tens of thousands of voters*, to separate crowds too. Rejected: a panel
   of 125 critics would pay for being smaller than a public poll. Shane also said crowds are not the
   concern.

**For where the numbers live**

1. *Two settings on the ranking configuration: the full-credit number (blank = median) and the
   curve's exponent* (chosen by Shane). He tunes both in the admin, the way he tunes penalty values.
2. *One setting, the number only*, with the curve fixed in code. Less for members to understand, but
   changing the curve needs a deploy.
3. *A named picker* (Median, or Fixed with Gentle / Medium / Steep). Reads best for members, but
   cannot be fine-tuned.

## Design

### Data

Two new columns on `ranking_configurations` (a migration; run annotaterb):

| Column | Type | Default | Meaning |
|---|---|---|---|
| `voter_count_full_credit` | integer, nullable | `NULL` | Voters at which penalty 13 reaches 0. `NULL` = use the median of the ranking's lists, as today. |
| `voter_count_curve_exponent` | decimal(10,2), not null | `1.5` | Shape of the curve. Only used when `voter_count_full_credit` is set. |

Validations (all configurations, global and member-owned):

- `voter_count_full_credit`: integer, 2 to 1,000,000, or nil. It cannot be 1: the curve divides by
  `ln(full_credit)`.
- `voter_count_curve_exponent`: present, greater than 0, at most 10 (the same bounds as `exponent`).

Both names join `RankingConfiguration::RANKING_SETTINGS`. That list already drives the member
form's permitted params, the API's `settings` object, the copy made when a member starts from the
official ranking (`My::RankingConfigurationsController#new_defaults`), and the "needs refresh" mark
in `Services::RankingConfigurations::Save`.

### The rule (`Rankings::WeightCalculatorV1`)

When `voter_count_full_credit` is **nil**, nothing changes: the median (or 50 when the ranking has
no counted lists), `max × (1 − voters / median)²`, the same `calculation` keys in
`calculated_weight_details`.

When it is **set** (call it `N`, and the exponent `k`):

- `voters <= 1` → the maximum.
- `voters >= N` → 0.
- otherwise → `max × (1 − ln(voters) / ln(N))^k`, clamped to `0..max`.

A null `number_of_voters` still means no penalty from this curve, as today.

With `max` 85, `N` 100 (what books will use):

| Voters | Today (median 16) | k = 2.0 | k = 1.5 (default) | k = 1.0 |
|---:|---:|---:|---:|---:|
| 1 | 85 | 85 | 85 | 85 |
| 2 | 65 | 61 | 67 | 72 |
| 5 | 40 | 36 | 45 | 55 |
| 10 | 12 | 21 | 30 | 43 |
| 14 | 1 | 16 | 24 | 36 |
| 25 | 0 | 8 | 14 | 26 |
| 50 | 0 | 2 | 5 | 13 |
| 75 | 0 | 0 | 1 | 5 |
| 100+ | 0 | 0 | 0 | 0 |

A higher exponent is gentler on mid-sized panels; a lower one is harsher. At 1.5 the charges for 2
to 5 voters are close to today's, and 10 voters pay what they paid before the audits (29).

The calculator has two copies of the voter-count arithmetic (the details path,
`calculate_voter_count_penalty_with_calculation_details`, and the plain path,
`calculate_voter_count_penalty_for_penalty`). The plain path has no callers today. Either delete it
or make both share one method the way `temporal_coverage_penalty` does; they must not disagree.

In fixed mode the `calculation` hash stored in `calculated_weight_details` records `voter_count`,
`full_credit_voter_count`, `exponent`, and a `formula` string, in place of `median_voter_count` and
`ratio`. Nothing reads those keys today besides tests (`Lists::WeightBreakdownComponent` shows the
penalty's value, not its arithmetic).

The two books waivers keep working unchanged: the one-voter waiver depends on the curve charging
its maximum at one voter, which holds in both modes; the crowd waiver's threshold (1,000) is
unrelated to the setting. Their comments mention "the median" and should be reworded to "the count
where the voter penalty starts".

### One place that knows the rule

Add a small public reader on `RankingConfiguration` that answers "what does this ranking measure
voter counts against": whether the number is fixed, the number itself (the fixed value, or the
median, or nil when a median ranking has no counted lists), and the exponent. The calculator, the
audit prompts and the explainer all read from it, so the three cannot drift. Its exact shape is the
builder's.

### Admin

`app/views/admin/ranking_configurations/_form.html.erb` (shared by every domain's admin) gets both
fields beside the other algorithm settings, `Admin::RankingConfigurationsController` permits them,
and the admin show page lists them. Blank in the first field means median.

`Actions::Admin::CreateNextYearConfiguration` copies both from its source configuration, as it does
`exponent`.

### Member form and pages

`app/views/my/ranking_configurations/_form.html.erb`, in the Settings card after "Lowest possible
weight":

```
Voters needed for full credit                    [ 100 ]
  A list with this many voters or more pays no voter-count penalty; smaller
  panels pay more the smaller they are. Leave blank to use the median voter
  count of the lists in this ranking.

Voter-count curve (exponent)                     [ 1.5 ]
  How quickly the penalty fades as panels grow. Higher values go easier on
  mid-sized panels. Only used when a number is set above.
```

The other settings' help text hard-codes "The official rankings use 3". These two differ by domain
(books will be 100, music and games blank), so their help text must not hard-code an official
value: either read it from the domain's official configuration or leave the note out.

The member show page lists the ranking's settings; add these two there ("median of its lists" when
blank).

A member ranking started from the official one copies both values: the form is pre-filled through
`new_defaults`, and `Services::RankingConfigurations::Create` copies the official configuration
with `dup`. One started from scratch gets the column defaults (median, 1.5).

Saving a change to either marks the ranking as needing a refresh, like any other setting.

### API and MCP

- `Api::Rankings::SETTING_TYPES` and `SETTING_DESCRIPTIONS`: `voter_count_full_credit` is an integer
  or null; `voter_count_curve_exponent` is a number. Model validation supplies the range errors
  (422), as for the other settings.
- `Api::V1::Books::MyRankingConfigurationResource` already emits every `RANKING_SETTINGS` key.
- `config/api/v1/openapi.yaml`: both properties in the settings schemas, the `required` list, and
  the prose that enumerates the settings (the MCP tools are described from this file).

### Audit prompts and penalty guidance

- `config/mcp/books/prompts/_list_research_rules.md.erb` line 25 states the median and the squared
  formula. It becomes one of two sentences, chosen from the ranking's rule: the existing one for a
  median ranking, or, for a fixed one, "On *ranking* a list needs *N* voters to pay no voter
  penalty. Below that the penalty is its maximum times (1 − ln(count) / ln(*N*)) to the power *k*,
  and a count of 1 or fewer takes the full penalty." `Services::AgentPrompts.median_voters` is
  replaced by whatever passes the rule in.
- `config/mcp/books/prompts/new_lists.md.erb` line 32 ("This ranking's median voter count moves as
  lists are added to it…") is shown only for a median ranking.
- `config/penalties/guidance.yml`: penalty 13's "it shrinks to 0 at the configuration's median voter
  count" becomes "it shrinks to 0 at the ranking's full-credit voter count: a fixed number where the
  ranking sets one, otherwise the median of its lists". Penalty 18's "could bring it near the
  median" becomes "could bring it near the count where the voter penalty starts".

### Public explainer

`Rankings::ConfigurationFactsComponent` has a row "Typical voters per list" fed by
`ExplainerData#median_voter_counts`. It becomes "Voters needed for full credit": the fixed number
where one is set, otherwise the median followed by "(median of its lists)", otherwise "not
recorded". Every query stays in `ExplainerData`, as that component's header comment requires.

Two more public texts describe the median rule and would be wrong for books once it uses a fixed
number. Both are shown on every domain, so the new wording fits either rule:

- Penalty 13's public description (`Penalties::Backfill::ENTRIES[13]` in `lib/tasks/penalties.rake`,
  stored on the penalty row). Now: "Applied automatically when fewer people voted than on a typical
  list. The fewer the voters, the larger the reduction. A poll of five is far easier to skew than a
  poll of five hundred." Becomes: "Applied automatically when few people voted. The fewer the
  voters, the larger the reduction. A poll of five is far easier to skew than a poll of five
  hundred."
- `Rankings::PenaltyTableComponent::INTROS["voter_participation"]`. The sentence "Where a list
  publishes its turnout we compare it against the typical list in our collection and reduce weight
  as it falls below that." becomes "Where a list publishes its turnout we reduce its weight the
  fewer people voted." The rest of the intro stays.

### Generated year lists

`Services::Lists::GenerateDynamicLists#assert_fields` sets `number_of_voters` on the "Greatest Books
of <year>" lists to the number of source lists in that year's ranking (a count of publications, not
people). In production today those lists hold 150 and pay nothing. If a generation run resets one
to a count below 100, it pays like any other list: about 7 points at 43, about 3 at 60 (exponent
1.5). No carve-out is added.

### Legacy re-import

`Services::BooksMigration::RankingConfigurationTransformer` does not name the new columns, so the
weekly `data_migration:all` (which re-saves the books configurations from legacy) leaves them alone.
Do not add them there.

### Docs

- `docs/features/rankings.md`: the voter-count rule, both modes.
- `docs/features/user-ranking-configurations.md`: the two new settings.
- `docs/features/list-audits.md`: the prompt's voter-count sentence now follows the ranking's rule.
- `docs/launch-todo.md`: a new sub-step under section 4 step 12 (after 12.6) with the production
  steps below.

## Production steps (after merge and deploy)

1. Deploy. The migration adds two columns; no weight changes.
2. `bin/rails penalties:load_guidance OVERWRITE=1` (empty `mismatched` and `missing`).
3. In the admin, edit penalty 13's public description to the new sentence above. By hand, not
   `penalties:backfill`: the backfill rewrites every listed penalty's description and would undo
   descriptions edited in the admin since it last ran.
4. In the admin, on the books primary ranking configuration: set "Voters needed for full credit" to
   100 and leave the exponent at 1.5 (or the value Shane settles on). Save, then Refresh Rankings.
5. Check: list 28 stays at 100. At exponent 1.5, list 196 (ABC Cultural, 50 voters) goes 95 → 90,
   list 588 (Booker, Best Translated Fiction, 19 voters) 90 → 72, list 561 (BBC Radio Oxford, 15
   voters) 85 → 63.
6. The books year configurations and the music and games rankings stay on the median unless Shane
   sets a number on them.

Step 4 is repeatable and safe to redo: it is a saved setting, and a refresh recomputes every weight
from it.

## What production looks like under it (simulated 2026-12-05, read-only)

Books primary, 621 active lists, full credit at 100, penalty 13 at 85:

| | Today | k = 2.0 | k = 1.5 | k = 1.0 |
|---|---:|---:|---:|---:|
| Total list weight | 14,448 | 13,548 | 11,974 | 9,968 |
| Lists at weight 75 or more | 48 | 31 | 25 | 21 |
| Current top 100 books still in the top 100 | – | 99 | 100 | 96 |
| Biggest rank move inside the current top 100 | – | 6 | 9 | 18 |

About 200 lists with 6 to 99 voters lose weight; the roughly 290 with 5 or fewer barely move at 1.5.
No list with 100 or more voters changes.

**The #1 book changes at 1.5:** *Ulysses* passes *The Great Gatsby*. At 2.0 the top 13 books keep
their places. At 1.0 the order becomes *Ulysses*, *In Search of Lost Time*, *The Great Gatsby*.

A side effect worth knowing: an estimated count now matters at every size up to 100, where before
it only mattered below 16. 105 books lists carry an estimated count.

## Testing

- `WeightCalculatorV1`: median mode unchanged (existing tests keep passing untouched); fixed mode at
  1 voter, between, exactly at and above the full-credit number; the exponent changing the result;
  null voter count; both code paths agreeing; the two waivers in fixed mode.
- `RankingConfiguration`: validations for both columns; both in `RANKING_SETTINGS`; the rule reader
  in both modes and with no counted lists.
- Member controller and `Save`: the fields are accepted, and changing either marks the ranking for
  refresh; a new ranking started from the official one copies both.
- Admin controller: the fields are permitted. `CreateNextYearConfiguration` copies them.
- API: both settings round-trip; null accepted for the first and refused for the second; a wrong
  type is a 400; out of range is a 422.
- `AgentPrompts`: each prompt carries the right sentence for a median ranking and a fixed one.
- `ConfigurationFactsComponent` and `ExplainerData`: the row in both modes.
- `Penalties::Backfill` and `PenaltyTableComponent`: update any test that pins the old sentences.
- E2E: extend `e2e/tests/books/member/ranking-configurations.spec.ts` and
  `e2e/tests/books/admin/ranking-configurations.spec.ts` to set and see the two fields.
- `bin/rails test`, `bundle exec standardrb`, annotaterb after the migration.

## Left to the builder

- The shape and name of the rule reader on `RankingConfiguration`.
- How the two prompt sentences are selected (a partial, a helper).
- Exact labels and help text in the admin form, following its existing style.
- Whether the member form's help text reads the official value or omits it.
- Number-field bounds and steps in the forms, consistent with the validations.

## Calls made in the design (for Shane to check)

- The second setting is stored and shown as an **exponent** (1.5), not a "steepness" number,
  because a higher value is gentler; the help text says which way it goes.
- Blank means median **with today's exact formula**. The new curve is only used with a fixed number;
  there is no "median with the new curve" combination.
- The setting is available on every domain's forms and API, defaulting to the median. Books is the
  only ranking Shane is expected to switch.
- Existing member rankings are not changed; new ones started from the official ranking copy it.
- Next-year configurations copy both values from their source.
- The explainer row is renamed "Voters needed for full credit".
- Full-credit range 2 to 1,000,000; exponent range above 0 up to 10.
- Two public sentences are reworded so they no longer say "typical list" (penalty 13's description
  and the "How many voted" intro on the rankings page). The exact wording is in "Public explainer".
- The generated "Greatest Books of <year>" lists get no exemption; they pay by their recorded count.
- Penalty 13's description is changed in production by hand in the admin, not with
  `penalties:backfill`.
