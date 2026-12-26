# Books filter: show the current year once it has lists

Approved by Shane 2026-12-25. Replaces the "last five full years" rule in
`2026-10-22-books-filter-panel-redesign-design.md` (Published, item 2).

## Why

The filter panel's "Best of a single year" buttons are the five years before the current one, so on
2026-12-25 they stop at 2025 although 105 lists already cover 2026. Best-of lists for a year only start
to appear in November or December, so always including the current year would be wrong for most of it.

## Behaviour

- Five buttons, newest first, no gaps.
- They start at the current year when `Books::RankingConfiguration.public_year_rankings` includes it
  (at least one active list and at least one ranked book). In December 2026: 2026, 2025, 2024, 2023, 2022.
- Otherwise they start at last year. On 2027-01-01 the row does not change; 2027 appears by itself once
  its first lists are in and ranked.
- Nothing else in the filter changes.

## Constraints

- Reuse the `public_year_rankings` scope, so the filter and `/rankings/years` agree about the current year.
- One extra existence query per render. The pages are edge-cached for 6 hours, so a new year can take
  about that long to appear.

## Approaches

1. **Follow the public year ranking (picked).** No dates to maintain, and it matches `/rankings/years`.
   Costs one small query.
2. Always include the current year. Simplest, but shows a near-empty year from January to November.
3. Switch on November 1. No query, but the date is a guess.

## Not included

The buttons still filter the main ranking by publication year. How many 2026 books that shows depends on
the year's rollup lists having been regenerated and the main ranking refreshed.

## Left to the builder

Method layout and test wording.
