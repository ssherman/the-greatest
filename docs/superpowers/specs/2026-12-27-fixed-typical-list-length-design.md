# Fixed typical list length on ranking configurations

Date: 2026-12-27. Status: approved 2026-12-27, with the public explanation added at
Shane's request.

## Why

*In Search of Lost Time* became the #1 book on 2026-12-27 without any new list putting it there.
A book near the top of a list earns a position bonus, and the size of that bonus is divided by the
median length of every books list on the site. Adding about 100 mostly short lists on 12-26 and 12-27 took
the median from 25 to 22, which raised the bonus on **every** list, old ones included. The book has high
placements on several heavy lists, so it gained most and passed *Ulysses* by 4.92 points.

The list length cancels out of the formula almost entirely. With the books settings (exponent 3,
bonus pool 3), first place on a list is worth about `12 / median` extra, as a share of the list's
weight: 55% at 22, 34% at 35, 24% at 50. So the median works as one site-wide dial for how much
position matters, and today whatever lists were added last turn that dial.

Shane's intent: rankings should be accurate, and adding small, low-quality lists should be safe.

## Goals

- A ranking can name a fixed typical list length, used in place of the median.
- On that ranking, the length of newly added lists can no longer change the position bonus on
  existing lists.
- Blank keeps today's rule exactly.

## Non-goals

- Locking any book at #1. At 35, *Ulysses* leads *The Great Gatsby* by 17 points of about 3,850, and
  enough real votes from small lists can still change that.
- Changing list weights, the minimum weight of 1, the 1-point floor per listed book, or the
  `weighted_list_rank` gem.
- Changing how the median is computed for rankings that keep it.

## Anti-goals

- **Nothing changes at deploy.** No score moves until someone sets the number and refreshes.
  Music and games are live and stay on their medians (100 and 200 today).

## Approaches

1. **A fixed number on the ranking configuration, blank = median** (Shane's choice, 2026-12-27).
   Stable, easy to explain, and the same pattern as `voter_count_full_credit`.
2. *Median of the ranking's own lists.* 34.5 today, but 500 more junk lists take it to 17 and
   *In Search of Lost Time* is #1 again.
3. *Median weighted by list weight.* 87 today, 70 after the same 500 lists. Drifts less, is harder
   to explain, and puts *The Great Gatsby* at #1.

## Design

**Data.** One new column on `ranking_configurations`: `typical_list_length`, integer, nullable, no
default. Validation: integer from 2 to 10,000, or blank. Run annotaterb.

**The rule.** `RankingConfiguration` gets one public reader that returns the fixed number, or
`List.median_list_count` for its list type when blank, and says which it is.
`ItemRankings::Calculator#call` and `ExplainerData` both read it, so the public page cannot disagree
with the scores. The median query is skipped when a number is set.

**Settings plumbing.** Add the name to `RankingConfiguration::RANKING_SETTINGS`. That already drives
the member form's permitted params, the copy made from the official ranking, the "needs refresh"
mark and the API's `settings` object. Also needed:

- the admin form, show page and permitted params
- the member form and show page ("median list length" when blank)
- `Services::RankingConfigurations::CreateYear`, which copies it from its source
- `Api::Rankings::SETTING_TYPES` and `SETTING_DESCRIPTIONS` (integer or null)
- `config/api/v1/openapi.yaml`

Help text: "How long a typical list is. A higher number makes a book's position on a list matter
less. Leave blank to use the median length of all lists, which moves as lists are added."

**Public rankings page (`/rankings`, all sites).** Shane asked for the setting to be explained
publicly. Every place reads the same rule as the calculator:

- "How something earns its score" gets a paragraph saying what the typical list length does, which
  number this ranking uses, and why it is fixed (or, on a median ranking, that it moves as lists are
  added).
- The settings table row shows "35 (set by us)" or "100 (median of all lists)", with a one-line
  explanation under the row's name.
- The figure at the top of the page gets the same label under the number. Without it, "Typical list
  length 35" would read as a measurement of the lists, and it is not one.

**Docs.** `docs/features/rankings.md`, `docs/features/user-ranking-configurations.md`, and the
production steps below in `docs/launch-todo.md` section 4.

## Production steps (Shane, after deploy)

1. In the admin, set "Typical list length" to **35** on the main books ranking. Save, then Refresh
   Rankings.
2. Set the same number on every books year ranking, then regenerate them. Only 2022 to 2026 change
   today: 2019 to 2021 were measured and do not move, and earlier years have no lists yet. New years
   copy from the latest year, so 2027 picks it up. The commands go in `docs/launch-todo.md`.
3. Check the main ranking: *Ulysses*, *The Great Gatsby*, *In Search of Lost Time*. If lists have
   been added since 12-27 the scores will differ a little.

To undo: clear the field and refresh.

## What it does in production (simulated 2026-12-27, read-only)

The simulation matched the live top 100 exactly, with scores equal to rounding.

| Main ranking at 35 | |
|---|---|
| Top 20 | *Jane Eyre* in, the Bible out |
| Top 100 | *Orlando* in, *King Lear* out |
| Biggest move for a book in the top 100 | 5 places |
| After 500 more junk lists (12 random trials) | at most 5 places, at most 1 book replaced; *Gatsby* is #1 in 4 of 12 |

35 is the median length of the main ranking's own lists today (34.5), and close to the site-wide
median of about 32 in early December. It is a judgment about how much position should matter:
*In Search of Lost Time* leads at 22 and below, *Ulysses* from 23 to 41, *The Great Gatsby* from 42.

Year rankings at 35: #1 stays the same in 2023, 2024, 2025 and 2026 and **changes in 2022**,
where *Trust* passes *The Candy House*. At most
2 books change in any year's top 100. The largest move is 17 places, in 2025.

## Testing

- `RankingConfiguration`: validation bounds, blank allowed, in `RANKING_SETTINGS`, the reader in both
  modes.
- `ItemRankings::Calculator`: blank gives the same scores as before; with a number set, adding many
  short lists that do not carry a book leaves that book's score unchanged (the regression test for
  this bug).
- `CreateYear`, `Save`, member and admin controllers, the API round trip, `ExplainerData` and
  `ConfigurationFactsComponent`: the new field in both modes.
- E2E: extend the existing member and admin ranking-configuration specs to set and see the field.
- `bin/rails test`, `bundle exec standardrb`.

## Calls made in the design (for Shane to check)

- Every year ranking gets 35 as well. They share the same moving median.
- The 8 existing member rankings stay on the median until their owners change them. New ones started
  from the official ranking copy its number.
- The setting is on every site's forms, blank by default. Books is the only one expected to use it.
