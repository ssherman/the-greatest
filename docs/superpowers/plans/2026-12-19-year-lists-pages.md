# Year Lists Pages Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Year content lives under `/rankings/years`. Add a year's lists page there, link to it from the index and the year page, and replace `/lists/year-end` with a redirect.

**Architecture:** A `lists` action on `Books::YearRankingsController` renders one public year ranking's active lists with `Lists::CardComponent`. `/lists/year-end` becomes a 301 to `/rankings/years`, and the code only it used is deleted.

**Tech Stack:** Rails 8, ViewComponent, DaisyUI 5 / Tailwind 4, Pagy (path-based), Minitest, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-19-year-lists-pages-design.md`

## Global Constraints

- Rails commands run from `web-app/`. Lint with `bundle exec standardrb` (never rubocop or brakeman).
- Pages use `PageComponent`, `PageHeaderComponent` and `PanelComponent`; no `container`. None of the removed daisyUI v4 classes; no `link link-hover` (use `link`). Read `docs/guides/style-guide.md` and `.claude/agents/ui-engineer.md`.
- The new page matches `/lists` (`app/views/books/lists/index.html.erb`): `PageComponent.new(shape: :wide)`, the same card grid, `Lists::CardComponent`, `@pagy.series_nav(slots: 5)` and "Page N of M".
- Controller tests assert behaviour (status, assigns, redirects), never HTML, CSS or copy. Rendering checks go in component tests or Playwright.
- Public = `Books::RankingConfiguration.public_year_rankings`. Anything else 404s.
- Year page panel cap: **10** lists. Lists page size: **50**.

## Review Focus

1. A year whose ranking is not public (`/rankings/years/1999/lists` with no lists) returns 404, not an empty page. Test in Task 1.
2. A page past the end (`/rankings/years/2025/lists/page/9`) returns 404, as on `/lists`. Test in Task 1.
3. The canonical for page 2 uses the page route, not `?page=2`, as the year page does. Test in Task 1.
4. Old links: `/lists/year-end/page/3` and `/lists/year-end?q=x` also 301 to `/rankings/years`. Test in Task 2.
5. The year page with 10 or fewer lists shows no "See all" link. Test in Task 1 (assign-level: `@more_lists` false).

---

### Task 1: The year lists page, and links to it

**Files:**
- Modify: `web-app/config/routes.rb` (next to the `rankings/years` routes, ~line 1284), `web-app/app/controllers/books/year_rankings_controller.rb`, `web-app/app/views/books/year_rankings/index.html.erb`, `web-app/app/views/books/year_rankings/show.html.erb`, `web-app/app/lib/sitemaps/books/year_rankings.rb`
- Create: `web-app/app/views/books/year_rankings/lists.html.erb`
- Test: `web-app/test/controllers/books/year_rankings_controller_test.rb`, `web-app/test/lib/sitemaps/books/year_rankings_test.rb`

**Interfaces:**
- Produces:
  - Routes `books_year_ranking_lists` (`GET /rankings/years/:year/lists`) and `books_year_ranking_lists_page` (`GET /rankings/years/:year/lists/page/:page`). Same constraints as the year routes: `year: /\d{4}/`, `page: /\d+/`, html only.
  - `Books::YearRankingsController#lists`. Assigns `@year_ranking`, `@year`, `@pagy`, `@ranked_lists` (RankedList rows, `with_active_list`, `includes(:list)`, ordered `weight DESC NULLS LAST, lists.id`), `@item_counts` (`{list_id => count}`, one grouped query, as `PublicListsController#index` builds it), `@canonical_path`, `@indexable = true`.
  - `#show` gains `@ranked_lists` limited to 10, and `@more_lists = @list_count > 10`.

- [ ] **Step 1: Write the failing controller tests.** Use `make_year_ranking_public(ranking_configurations(:books_year_2025))`.
  - `lists` for 2025 → 200. `view_assigns["ranked_lists"].map(&:list_id)` includes the year list. `indexable` is true. `canonical_path` is `"/rankings/years/2025/lists"`.
  - `/rankings/years/2025/lists/page/2` with 51+ active lists on the ranking → `canonical_path` is `"/rankings/years/2025/lists/page/2"`. With fewer lists, the same URL → 404 (Review Focus 2, 3).
  - `/rankings/years/1999/lists` with no public 1999 ranking → 404 (Review Focus 1).
  - `show` with 11 active lists → `ranked_lists.size == 10` and `more_lists` is true. With 1 list → `more_lists` is false (Review Focus 5).
  - Sitemap source test: entries include `/rankings/years/2025/lists` for a public year, and none for a hidden year.
- [ ] **Step 2: Run and see them fail.** `bin/rails test test/controllers/books/year_rankings_controller_test.rb test/lib/sitemaps/books/year_rankings_test.rb`
- [ ] **Step 3: Implement.**
  - Routes, and the `lists` action: `cache_for_show_page`, `ads_eligible`, `pagy_path(..., limit: 50)`.
  - View `lists.html.erb`:
    - `PageComponent(:wide)`, with `PageHeaderComponent(title: "#{@year_ranking.name}: the lists", description: "#{pluralize(@pagy.count, "year-end list")}, heaviest first")`.
    - `YearListsExplainerComponent.new(variant: :short, year_ranking: @year_ranking)`.
    - The `/lists` card grid with `Lists::CardComponent` (path `books_list_path`, noun "books") and its pagination block.
    - Footer links: "See the ranked books" (year page) and "All years" (`/rankings/years`), class `link`.
    - The `content_for` title, meta description and canonical, following `show.html.erb`.
  - Index row: wrap the list count in `link_to ..., books_year_ranking_lists_path(year:), class: "link"`.
  - Year page panel: render the capped list, plus `link_to "See all #{pluralize(@list_count, "list")}", books_year_ranking_lists_path(year: @year), class: "link"` when `@more_lists`.
  - Sitemap source: emit both `/rankings/years/<year>` and `/rankings/years/<year>/lists`. Fix `count` and `entries` paging so the two entries per year stay consistent.
- [ ] **Step 4: Run them and see them pass.** Same command, plus `bin/rails test test/controllers/books test/lib/sitemaps test/integration/sitemap_consistency_test.rb test/lint`.
- [ ] **Step 5: Commit.**

### Task 2: Retire `/lists/year-end`

**Files:**
- Modify: `web-app/config/routes.rb` (~1311-1313), `web-app/app/controllers/books/lists_controller.rb`, `web-app/app/views/books/lists/_tabs.html.erb`, `web-app/app/lib/sitemaps/registry.rb` (`STATIC_PATHS[:books]`), `web-app/e2e/tests/books/year-rankings.spec.ts`, `docs/features/year-rankings.md`, `docs/manifest.yml` (only if its summary names `/lists/year-end`)
- Delete: `web-app/app/views/books/lists/year_end.html.erb`, `web-app/app/lib/books/year_lists_query.rb`, `web-app/test/lib/books/year_lists_query_test.rb`, and the year-end tests in `web-app/test/controllers/books/lists_controller_test.rb`

**Interfaces:**
- Consumes: `books_year_rankings_path` and `books_year_ranking_lists_path` (Task 1).

- [ ] **Step 1: Write the failing tests.**
  - `GET /lists/year-end`, `/lists/year-end/page/3` and `/lists/year-end?q=x` each → 301 to `/rankings/years` (Review Focus 4).
  - The sitemap consistency test no longer expects `/lists/year-end`.
- [ ] **Step 2: Run and see them fail.**
- [ ] **Step 3: Implement.**
  - Replace the two routes with `get "lists/year-end(/page/:page)", to: redirect("/rankings/years", status: 301)`. It must stay declared before `lists/:id`.
  - Delete the `year_end` action (and its `ads_eligible` entry), the view, the query and its test.
  - `_tabs.html.erb`: the "Year-end lists" tab links to `books_year_rankings_path`. Drop the `:year_end` active state and fix the header comment.
  - Remove `/lists/year-end` from `STATIC_PATHS`.
  - E2E:
    - Replace the `/lists/year-end` test with: from `/lists`, the "Year-end lists" tab lands on `/rankings/years`.
    - Add: on `/rankings/years`, a "N lists" link opens `/rankings/years/<year>/lists` and shows list cards. Skip with a reason when no year is public.
  - Docs: update `docs/features/year-rankings.md` (public pages section) and the manifest summary if it names the old page.
- [ ] **Step 4: Verify.** From `web-app/`:
  - `bin/rails test`: 0 failures, no new warnings.
  - `bundle exec standardrb`
  - `CI=1 bin/rails zeitwerk:check`
  - E2E: check port 3000 as AGENTS.md shows, then `yarn build:all`. Start `bin/rails server` in the background, run `yarn test:e2e e2e/tests/books/year-rankings.spec.ts e2e/tests/books/lists.spec.ts`, then stop that server.
- [ ] **Step 5: Commit.**
