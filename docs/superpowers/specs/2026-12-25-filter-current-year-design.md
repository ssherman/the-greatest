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

## Addition: new eras

Approved by Shane 2026-12-25, after the change above merged (#672). The old set (Since 2000, 1950–1999,
1900–1949, 1800s, Before 1800) spent two of five buttons on books before 1900 and had nothing newer
than "Since 2000".

- New set: 2020–present, 2010s, 2000s, 1990s, 1980s, 1950–1979, 1900–1949, Before 1900. Every year
  falls in exactly one.
- "Before 1900" stays because those books, about 10% of the ranked ones, fill 47 of the main ranking's
  top 100 (development database, 2026-12-25).
- No more buttons than this; it has to stay short on a phone. Eight take three rows at 320 and 390 px.
- Not picked: a five-button set with "21st century". It overlaps 2020–present and has no quick way to
  pick the 1980s, 1990s or 2010s.
