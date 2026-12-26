# Filter Current Year Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The books filter's single-year buttons include the current year once that year has a public ranking.

**Architecture:** `Books::FilterModalComponent#recent_years` picks its newest year by asking the existing `Books::RankingConfiguration.public_year_rankings` scope whether the current year is in it.

**Tech Stack:** Rails 8, ViewComponent, Minitest with fixtures.

**Spec:** `docs/superpowers/specs/2026-12-25-filter-current-year-design.md`

## Global Constraints

- Always five buttons, newest first, no gaps (`RECENT_YEAR_COUNT = 5` stays).
- Reuse `public_year_rankings`; do not write a second visibility rule.
- Run Rails commands from `web-app/`. Lint with `bundle exec standardrb`.

## Review Focus

- January 1, when the new year has no public ranking: the row is the same as on December 31. Pinned in Task 1.
- The current year's ranking exists but is empty (the daily job creates it on January 1): the year is not shown. Pinned in Task 1.

---

### Task 1: Start the year buttons at the current year when it is public

**Files:**
- Modify: `web-app/app/components/books/filter_modal_component.rb:119-121`
- Modify: `docs/features/year-rankings.md` ("Public pages" list)
- Test: `web-app/test/components/books/filter_modal_component_test.rb:87-100`

**Interfaces:**
- Consumes: `Books::RankingConfiguration.public_year_rankings` (scope); test helper `make_year_ranking_public(config)`; fixture `ranking_configurations(:books_year_2025)`, a 2025 ranking that is not public until the helper is called.
- Produces: nothing new. `recent_years` stays private and returns an array of 5 integers.

- [ ] **Step 1: Write the failing tests**

Add a private helper `single_years` to the test class that returns the `data-start` values of the
`yearPreset` buttons whose `data-start` is present and equals `data-end` (the selection the current test
does inline). Replace the test "recent year buttons are the five years before this year" with these,
keeping its per-button checks (`data-action`, `aria-pressed`, `type`) in the first one:

```ruby
test "year buttons start at the current year once its ranking is public" do
  make_year_ranking_public(ranking_configurations(:books_year_2025))
  travel_to(Date.new(2025, 12, 25)) { render_modal }

  assert_equal %w[2025 2024 2023 2022 2021], single_years
end

test "year buttons start at last year while the current year's ranking is empty" do
  travel_to(Date.new(2025, 6, 1)) { render_modal }

  assert_equal %w[2024 2023 2022 2021 2020], single_years
end

test "year buttons do not change on January 1" do
  make_year_ranking_public(ranking_configurations(:books_year_2025))
  travel_to(Date.new(2026, 1, 1)) { render_modal }

  assert_equal %w[2025 2024 2023 2022 2021], single_years
end
```

- [ ] **Step 2: Run them**

Run: `bin/rails test test/components/books/filter_modal_component_test.rb`
Expected: only "start at the current year once its ranking is public" fails, with 2024–2020 as the actual years.

- [ ] **Step 3: Change `recent_years`**

Newest year is `Date.current.year` if `Books::RankingConfiguration.public_year_rankings.exists?(year: Date.current.year)`,
else the year before. Return that year and the four before it. Add a short comment saying why: best-of
lists for a year only arrive in November or December.

- [ ] **Step 4: Document it**

Add a bullet to "Public pages" in `docs/features/year-rankings.md`: the filter panel's "Best of a single
year" buttons (`Books::FilterModalComponent`) show five years, starting at the current year once it is
public and at last year until then.

- [ ] **Step 5: Verify**

Run: `bin/rails test test/components/books/filter_modal_component_test.rb`, then `bin/rails test`, then `bundle exec standardrb`
Expected: all pass, no lint offenses. The existing E2E test in `e2e/tests/books/filters.spec.ts` clicks
whichever year is first, so it needs no change.

- [ ] **Step 6: Commit**

```bash
git add web-app/app/components/books/filter_modal_component.rb web-app/test/components/books/filter_modal_component_test.rb docs/features/year-rankings.md
git commit -m "Books filter: show the current year once its ranking is public"
```
