# Year lists pages — Design (small change)

Date: 2026-12-19
Status: Approved by Shane 2026-12-19
Follows: `2026-12-18-year-list-routing-design.md` (PR #649, merged and deployed)

## Why

`/lists/year-end` (shipped in #649) shows every year's lists in one long page grouped by year, which
reads oddly. Shane wants one place for year content: `/rankings/years`. From there a reader opens a
year's ranked books, or that year's lists.

## What changes

- **`/lists` tab "Year-end lists"** links to `/rankings/years`. The tab bar stays, so readers of
  `/lists` still see that year lists exist.
- **`/rankings/years`**: each row's title links to the year page (as now). The "N lists" count becomes
  a link to the new year lists page. The books count stays plain text.
- **New `/rankings/years/:year/lists`** (and `/page/:page`): that year's active lists, heaviest first
  on the year ranking, 50 a page, rendered with `Lists::CardComponent` like `/lists`. A header naming
  the year ("The Best Books of 2025: the lists"), the short explainer, a link back to the year's books.
  Indexable, self-canonical (page route past page 1), edge-cached like the year pages, in the sitemap.
  404 for a year that is not public (`public_year_rankings`), and for a page past the end.
- **Year page (`/rankings/years/:year`)**: the "Built from these lists" panel shows the 10 heaviest
  lists plus "See all N lists" linking to the new page (today it lists every one).
- **`/lists/year-end`** and its page route 301 to `/rankings/years`. Removed: `Books::ListsController#year_end`,
  its view, `Books::YearListsQuery` and its test, its sitemap entry, its controller tests and its E2E
  test. Kept: the book page's year-end group and `BookListingsQuery.year_listings`.

## Design consistency

The new page follows the existing books pages: `PageComponent` (`:wide`, a card grid, like `/lists`),
`PageHeaderComponent`, `Lists::CardComponent`, the same pagination markup as `/lists`
(`@pagy.series_nav`, "Page N of M"). No new visual patterns. No `link link-hover`.

## Approaches

Linking "N lists" to the existing `/rc/:id/lists` was considered and rejected: it is noindex, its
title is generic, and it has no explanation. A dedicated year URL is indexable and names the year.

## Left to the builder

Controller placement (a `lists` action on `Books::YearRankingsController` is the natural fit), test
shapes, and E2E wording.
