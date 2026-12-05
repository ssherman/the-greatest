# Book page lists by weight, and the raw score — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Show a book's rank, raw score and list count on its page, sort its lists card by list weight with the book's position on each, and return `score` beside `rank` everywhere the API returns a book or author.

**Architecture:** A small value object, `Api::RankAndScore`, carries rank and score together into `BookResource` and `AuthorResource`. One query object, `Books::BookListingsQuery`, builds "this book's lists with weights, heaviest first" for both the book page and `GET /api/v1/books/:slug/lists`. The page gets two ViewComponents: a three-box stats row and the lists card.

**Tech Stack:** Rails 8, Alba resources, openapi_first conformance in tests, ViewComponent, daisyUI 5.7 on Tailwind 4, Minitest 6 + Mocha, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-03-book-page-lists-and-score-design.md`. Agreed mockup: `/home/shane/dev/the-greatest/.superpowers/brainstorm/148746-1796357989/content/combined-v3.html` (outside this worktree, gitignored).

## Global Constraints

- Run every Rails/yarn command from `web-app/`. Lint is `bundle exec standardrb`, never `bin/rubocop`. No brakeman.
- Inside `Api::V1::Books`, root-anchor every model and lib reference (`::Books::…`, `::Api::RankAndScore`, `::RankedItem`).
- `score` in JSON is a number (`3873.16`), never a string, and is `null` exactly when `rank` is `null`. It is the score from the same `RankedItem` as `rank`.
- `score` comes directly after `rank` in both resources and both OpenAPI schemas (key order is the schema order).
- Page score format: two decimals with a thousands delimiter, `3,873.16` (`number_with_precision(score, precision: 2, delimiter: ",")`).
- Weight badge copy is exactly `Weight N%` (as `Lists::CardComponent`). Position copy is `#P of C`.
- Lists sort: `ranked_lists.weight DESC NULLS LAST, lists.name ASC, lists.id ASC`.
- 25 list rows always visible; the rest inside a native `<details>`, summary `Show all N lists`. No JavaScript.
- Every stats box has three lines (title, value, description). A box without the third line drops its number below the others.
- Unchanged: `UserLists::CardWidgetComponent`, `Reviews::WidgetComponent`, the `#review_summary_line` and `#review_widget` targets and their order.
- daisyUI 5 / Tailwind 4 only. None of the removed classes (`form-control`, `label-text`, `*-bordered`, `table-hover`, `tabs-boxed`, …). List names use `link`, not `link link-hover`.
- Components are created with `bin/rails generate component <Name> <args>`, never by hand. Task 4 is UI work: dispatch its implementer as the **UI Engineer** agent.
- Controller tests assert behaviour (status, assigns, hrefs), never copy or CSS. Minitest 6: `assert_nil`, never `assert_equal nil`.

## Review Focus

1. **A book viewed under another ranking (`/rc/:id/book/:slug`).** Rank, score, weights and the list set must all be that configuration's, not the primary's. Pinned in Task 4.
2. **A `RankedItem` with a score but a nil rank.** The API must return `score: null`, and the page must show no stats row. Pinned in Tasks 1 and 4.
3. **Exactly 25 lists vs 26.** 25 renders no `<details>`; 26 renders one row inside it. Pinned in Task 4.
4. **A list that feeds the configuration but has no weight yet (`ranked_lists.weight` NULL).** It sorts after every weighted list and shows no badge. Pinned in Tasks 3 and 4.
5. **A book on many lists.** Page query count must not grow with the number of lists (item counts batched, lists preloaded). Pinned in Task 4.

---

### Task 1: `score` on every API book

**Files:**
- Create: `web-app/app/lib/api/rank_and_score.rb`
- Modify: `web-app/app/lib/api/v1/books/book_resource.rb`
- Modify: `web-app/app/lib/books/author_books_query.rb` (select `ranked_score`)
- Modify controllers in `web-app/app/controllers/api/v1/books/`: `books_controller.rb`, `category_books_controller.rb`, `author_books_controller.rb`, `discover_books_controller.rb`, `list_items_controller.rb`
- Modify: `web-app/app/controllers/concerns/api/library.rb` (`ranks_for`)
- Modify: `web-app/config/api/v1/openapi.yaml` (`Book` schema)
- Modify: `docs/features/public-api.md` (one bullet)
- Test: `web-app/test/lib/api/rank_and_score_test.rb` (new), and the existing tests in `web-app/test/controllers/api/v1/books/` for `books`, `category_books`, `author_books`, `discover_books`, `list_items`, `book_searches`, `similar_books`, `my/list_books`; `web-app/test/lib/books/author_books_query_test.rb`

**Interfaces:**
- Produces: `Api::RankAndScore = Data.define(:rank, :score)`.
  - `Api::RankAndScore.new(rank:, score:)` normalizes: `score` becomes `score.to_f`, or `nil` when `rank` or `score` is nil.
  - `Api::RankAndScore.of(ranked_item_or_nil)` builds one from a `RankedItem`.
  - `Api::RankAndScore.none` is rank nil, score nil.
- Produces: `BookResource` takes `params: {rank_and_score: Api::RankAndScore}`. When the key is absent it uses `RankAndScore.of(book.primary_ranked_item)`. The old `params[:rank]` is removed.
- Produces: `Books::AuthorBooksQuery` rows carry `ranked_score` beside `ranked_position` (`NULL::numeric` in the no-configuration branch).
- Produces: `rankings_for(book_ids) -> {book_id => Api::RankAndScore}`, replacing `ranks_for` in both `ListItemsController` and `Api::Library`. It plucks `:item_id, :rank, :score` in the same single query.

- [ ] **Step 1: Write the failing value-object test** `test/lib/api/rank_and_score_test.rb`:
  - `RankAndScore.new(rank: 1, score: BigDecimal("3873.16"))` → `rank == 1`, `score == 3873.16`, `score.is_a?(Float)`.
  - `RankAndScore.new(rank: nil, score: BigDecimal("12.5")).score` is nil (Review Focus 2).
  - `RankAndScore.of(nil)` equals `RankAndScore.none`, and both fields are nil.
  - `RankAndScore.of(RankedItem.new(rank: 2, score: 90))` → `[2, 90.0]`.
- [ ] **Step 2: Run** `bin/rails test test/lib/api/rank_and_score_test.rb`. Expected: FAIL, `uninitialized constant Api::RankAndScore`.
- [ ] **Step 3: Implement `Api::RankAndScore`** as a `Data.define` with an overriding `initialize(rank:, score:)` that calls `super` with the normalized score. Give `of` and `none` as class methods. Don't define a `NONE` constant inside the `Data.define` block: constants assigned in that block land in the enclosing `Api` module.
- [ ] **Step 4: Run** the test again. Expected: PASS.
- [ ] **Step 5: Write failing API tests**, one per call site, each asserting `json[:data]…[:score]` equals the `RankedItem`'s score as a Float (fixture setups create them with `score: 100`, `90`, …). Also pin that the key is present with a nil value on an unranked book:
  - `books_controller_test.rb`: index rows carry `score: 100.0`; show carries the primary score; nested show `/api/v1/ranking_configurations/:id/books/:slug` carries the named configuration's score (existing year-configuration setup at line ~157: `90.0` for war_and_peace) and `nil` when that configuration does not rank the book; nested index carries the named configuration's scores.
  - `category_books_controller_test.rb`, `author_books_controller_test.rb` (bare and nested), `discover_books_controller_test.rb`, `list_items_controller_test.rb`, `book_searches_controller_test.rb`, `similar_books_controller_test.rb`, `my/list_books_controller_test.rb`: rows carry the primary score, and an unranked book has `score: nil`.
  - Add to the `books_controller_test.rb` show test: a `RankedItem` with `rank: nil, score: 40` gives `rank: nil, score: nil` (Review Focus 2).
  - `author_books_query_test.rb`: rows expose `ranked_score` equal to the `RankedItem` score, and nil when there is no configuration.
- [ ] **Step 6: Run** `bin/rails test test/controllers/api/v1/books test/lib/books/author_books_query_test.rb`. Expected: FAIL. The new assertions find no `score` key, and the old tests still pass.
- [ ] **Step 7: Implement.**
  - `BookResource`: replace the `rank` attribute with `rank` + `score` read from one private `rank_and_score(book)` helper, with `score` defined directly after `rank`.
  - Call sites:
    - `books#index` and `category_books#index`: `RankAndScore.of(ranked_item)`.
    - Nested `books#show`: `pick(:rank, :score)` into `RankAndScore.new`.
    - Bare `books#show`: no param.
    - `author_books` and `discover`: `RankAndScore.new(rank: book.ranked_position, score: book.ranked_score)`. `SavedSearchQuery.hydrate` already selects `ranked_score`.
    - `list_items` and `my/list_books`: `rankings_for(ids).fetch(id, RankAndScore.none)`.
    - `book_searches` and `similar_books`: unchanged, because the resource falls back to the preloaded `primary_ranked_item`.
  - `AuthorBooksQuery`: add `ranked_items.score AS ranked_score`, and `NULL::numeric AS ranked_score` in the no-configuration branch.
  - `openapi.yaml` `Book`: add `score` to `required` after `rank`, and to properties after `rank`: `type: [number, "null"]`, description `"Raw score on the same ranking as rank: the sum of what each list it appears on contributes. null exactly when rank is null."`
  - `docs/features/public-api.md`: one bullet saying every book row carries `score` beside `rank`, from the same configuration, as a number, null exactly when `rank` is.
- [ ] **Step 8: Verify no stale call site.** Run `grep -rn "params: {rank:" app/controllers app/lib`. Expected: no output.
- [ ] **Step 9: Run** `bin/rails test test/controllers/api test/lib/api test/lib/books/author_books_query_test.rb test/controllers/books/authors_controller_test.rb`. Expected: PASS, including every `assert_api_conform`.
- [ ] **Step 10: Commit.**
```bash
git add -A web-app/app web-app/config/api web-app/test docs/features/public-api.md
git commit -m "API: return each book's raw score beside its rank"
```

### Task 2: `score` on every API author

**Files:**
- Modify: `web-app/app/lib/api/v1/books/author_resource.rb`, `web-app/app/controllers/api/v1/books/authors_controller.rb`
- Modify: `web-app/config/api/v1/openapi.yaml` (`Author` schema), `docs/features/public-api.md` (extend Task 1's bullet to authors)
- Test: `web-app/test/controllers/api/v1/books/authors_controller_test.rb`, `author_searches_controller_test.rb`

**Interfaces:**
- Consumes: `Api::RankAndScore` (Task 1).
- Produces: `AuthorResource` takes `params: {rank_and_score:}`, with the same fallback as `BookResource`: `RankAndScore.of(author.primary_ranked_item)`.

- [ ] **Step 1: Write failing tests:**
  - The authors index rows carry the author `RankedItem`'s score as a Float.
  - Show carries the primary author ranking's score, and `score: nil` for an unranked author.
  - Author search rows carry the score.
- [ ] **Step 2: Run** `bin/rails test test/controllers/api/v1/books/authors_controller_test.rb test/controllers/api/v1/books/author_searches_controller_test.rb`. Expected: FAIL on the missing `score`.
- [ ] **Step 3: Implement.** `AuthorResource` gets `rank` + `score` the same way as `BookResource`. `authors#index` passes `RankAndScore.of(ranked_item)`; show and search use the fallback. In `openapi.yaml` `Author`, add `score` after `rank` (required, `[number, "null"]`, description "Raw score on the primary author ranking. null exactly when rank is null.").
- [ ] **Step 4: Run** `bin/rails test test/controllers/api test/lib/api`. Expected: PASS.
- [ ] **Step 5: Commit** with message `API: return each author's raw score beside its rank`.

### Task 3: One query for a book's lists, shared by the API

**Files:**
- Create: `web-app/app/lib/books/book_listings_query.rb`
- Modify: `web-app/app/controllers/api/v1/books/book_lists_controller.rb` (delete `listings_for`'s SQL; call the query)
- Modify: `web-app/app/controllers/api/v1/books/base_controller.rb` (`item_counts_for` delegates to `BookListingsQuery.item_counts`)
- Modify: `docs/features/public-api.md` (book-lists sentence: ties by list name)
- Test: `web-app/test/lib/books/book_listings_query_test.rb` (new), `web-app/test/controllers/api/v1/books/book_lists_controller_test.rb`

**Interfaces:**
- Produces: `Books::BookListingsQuery.call(book:, ranking_configuration:, fed_only:) -> ActiveRecord::Relation<ListItem>`.
  - Each row is one of the book's `list_items` on an active books list (`::Books::ListsQuery.active_list_conditions`). It carries a `weight` attribute (`ranked_lists.weight` on that configuration), has `:list` preloaded (`preload`, not `includes`: the custom select clashes with an eager-load join), and is ordered per the Global Constraints.
  - `fed_only: true` joins `ranked_lists` with an INNER JOIN, so only the lists that configuration feeds come back.
  - `fed_only: false` uses a LEFT OUTER JOIN, so lists off the configuration come back with `weight` NULL.
  - `ranking_configuration: nil, fed_only: false` returns every active list with `NULL::integer AS weight`, ordered `lists.name, lists.id`.
  - `ranking_configuration: nil, fed_only: true` returns `ListItem.none`.
- Produces: `Books::BookListingsQuery.item_counts(list_ids) -> {list_id => Integer}`. It counts catalog book items per list, the same semantics as today's API `item_counts_for`, and returns `{}` for an empty input.

- [ ] **Step 1: Write the failing query test.** Reuse `book_lists_controller_test.rb`'s `list_with` setup idea and create lists inline.
  - "fed_only orders weight desc, nulls last, then name, then id": two lists at weight 50 named "B" and "A", one at 80, one fed with NULL weight. Expected order: 80, A, B, NULL. Two lists with the same name and weight come back in id order.
  - "fed_only excludes lists the configuration does not feed, and inactive lists".
  - "not fed_only keeps unfed active lists with a nil weight, last".
  - "a nil configuration gives every active list with nil weight in name order".
  - "each row exposes weight and the preloaded list". Assert `rows.first.association(:list).loaded?`.
  - "item_counts counts catalog book items per list". A provisional book's row is not counted.
- [ ] **Step 2: Run** `bin/rails test test/lib/books/book_listings_query_test.rb`. Expected: FAIL, uninitialized constant.
- [ ] **Step 3: Implement** the query by moving the SQL out of `BookListsController#listings_for`. Keep its comments about `preload` and the integer-cast id interpolation.
- [ ] **Step 4: Point the API at it.** The bare route calls `call(book:, ranking_configuration: ::Books::RankingConfiguration.default_primary, fed_only: false)`; the nested route uses `fed_only: true` with the named configuration. `item_counts_for` returns `::Books::BookListingsQuery.item_counts(list_ids)`.
- [ ] **Step 5: Update the API test** "with no primary ranking configuration every weight is null and the order is by list id". Rename it to "…the order is by list name", with the expected order `Unweighted, Weighted high, Weighted low, Year only`. Add "equal weights order by list name" on the bare route.
- [ ] **Step 6: Run** `bin/rails test test/lib/books/book_listings_query_test.rb test/controllers/api/v1/books`. Expected: PASS.
- [ ] **Step 7:** Update the book-lists sentence in `docs/features/public-api.md` ("weighted lists first", then by list name). Commit with message `Share one weighted query for a book's lists`.

### Task 4: Book page — stats row and lists card (UI Engineer)

**Files:**
- Generate: `bin/rails generate component Books::RankStats ranked_item ranked_count list_count`, which creates `web-app/app/components/books/rank_stats_component.{rb,html.erb}` and its test.
- Generate: `bin/rails generate component Books::ListAppearances listings item_counts`, which creates `web-app/app/components/books/list_appearances_component.{rb,html.erb}` and its test.
- Modify: `web-app/app/controllers/books/books_controller.rb` (`show`)
- Modify: `web-app/app/views/books/books/show.html.erb` (replace the rank sentence and the "Appears on" card)
- Modify: `web-app/app/components/rankings/page_component.html.erb:124,161` (heading anchors)
- Test: `web-app/test/components/books/rank_stats_component_test.rb`, `web-app/test/components/books/list_appearances_component_test.rb`, `web-app/test/controllers/books/books_controller_test.rb`

**Interfaces:**
- Consumes: `Books::BookListingsQuery.call(…, fed_only: true)` and `.item_counts` (Task 3).
- Produces: the controller assigns `@listings` (Array of ListItem with `weight`), `@list_item_counts` (Hash), and `@ranked_count`. `@ranked_count` is an Integer, the count of the configuration's `ranked_items` with a non-null rank, set only when `@ranked_item` is present; otherwise nil. `@list_items` is removed.
- Produces: `Books::RankStatsComponent.new(ranked_item:, ranked_count:, list_count:)`. It renders nothing when `ranked_item` is nil, and carries `data-testid="rank-stats"`.
- Produces: `Books::ListAppearancesComponent.new(listings:, item_counts:)`, with `VISIBLE = 25`. It renders nothing when `listings` is empty. The card has `id="lists"`, `data-testid="book-lists"` and `scroll-mt-24`. Each row is an `li` with `data-testid="book-list-row"` and `data-weight="<weight or empty>"`.
- Anchors on the rankings page: `id="list-weights"` on "How a list earns its weight", and `id="how-scores-work"` on "How something earns its score". Both headings also get `scroll-mt-24`.

- [ ] **Step 1: Write failing component tests.**
  - `RankStats`, built from `RankedItem.new(rank: 1, score: BigDecimal("3873.16"))`, `ranked_count: 21249`, `list_count: 111`:
    - It shows `#1`, `of 21,249 books`, `3,873.16` and `111`.
    - "how scores work" links to `/rankings#how-scores-work`; "see the lists" links to `#lists`.
    - Exactly three `.stat` elements, each with a `.stat-desc`.
    - A score of 100 renders `100.00`.
    - `ranked_item: nil` renders nothing.
    - With `list_count: 0`, the third line is the plain text `none`, not a link.
  - `ListAppearances`, with rows built as `ListItem.new(list: Books::List.new(...), position:)` and `weight` set via `define_singleton_method` or an attribute double:
    - 25 rows renders 25 `book-list-row` and no `details` (Review Focus 3).
    - 26 rows renders 25 rows outside `details` and 1 inside, with the summary text `Show all 26 lists`.
    - A row with weight 97, position 20 and item count 100 shows `Weight 97%` and `#20 of 100`.
    - A nil weight shows no badge (Review Focus 4). A nil position shows no `#`.
    - Source "Le Monde" with year 1999 renders `Le Monde · 1999`. No source and no year renders no meta line. A yearly award shows `Yearly Award` in place of the year, as `Lists::CardComponent#source_line` does.
    - Every list name links to `/lists/:id` with class `link` and no `link-hover`.
    - "About weights" links to `/rankings#list-weights`.
    - An empty `listings` renders nothing.
- [ ] **Step 2: Run** `bin/rails test test/components/books/rank_stats_component_test.rb test/components/books/list_appearances_component_test.rb`. Expected: FAIL.
- [ ] **Step 3: Build both components** to match `combined-v3.html`:
  - The `stats` row uses `stats stats-vertical sm:stats-horizontal border border-base-300 bg-base-100`.
  - Rows are a `divide-y divide-base-300` list. The name and meta sit on the left; the `badge badge-primary badge-sm` and the position sit on the right.
  - The row markup is written once (a private row partial or a sub-template loop), not duplicated for the `<details>` part.
  - Card heading `Appears on <%= pluralize(listings.size, "list") %>`. Under it: `Heaviest first. A list's weight is how much it counts toward the ranking.` followed by the "About weights" link.
- [ ] **Step 4: Run** the component tests. Expected: PASS.
- [ ] **Step 5: Write failing controller tests** in `books_controller_test.rb`. Lists are created inline as in the existing "list names on the book page link to the list" test.
  - "show assigns the book's lists heaviest first": `@listings.map(&:list_id)` in weight order, with a NULL-weight fed list last.
  - "show assigns batched item counts for the lists": `@list_item_counts`.
  - "a ranked book assigns the configuration's ranked count": `@ranked_count` equals the number of non-null-rank `RankedItem`s. An unranked book gets nil (Review Focus 2: the existing null-rank test also asserts `ranked_count` is nil).
  - "under another configuration the lists and weights are that configuration's" (Review Focus 1): `ranking_configurations(:books_inherited)`. A list fed only to it, with weight 70, appears with weight 70 under `/rc/:id/book/:slug` and is absent from `/book/:slug`.
  - "rendering many lists costs the same number of queries" (Review Focus 5): follow the warm-then-measure pattern of "renders any number of reviews with the same number of queries", going from 1 list to 30, and `assert_select "[data-testid='book-list-row']", 30`.
  - Keep "list names on the book page link to the list" passing.
- [ ] **Step 6: Run** `bin/rails test test/controllers/books/books_controller_test.rb`. Expected: the new tests FAIL.
- [ ] **Step 7: Wire it up.**
  - Controller: replace the `@list_items` block with the three assigns. `@ranked_count` is only queried when `@ranked_item` is present.
  - View: replace the `<% if @ranked_item %>` rank sentence with `render Books::RankStatsComponent.new(ranked_item: @ranked_item, ranked_count: @ranked_count, list_count: @listings.size)`, and the "Appears on" card with `render Books::ListAppearancesComponent.new(listings: @listings, item_counts: @list_item_counts)`. Everything else stays put.
  - Add the two heading anchors to `Rankings::PageComponent`.
- [ ] **Step 8: Run** `bin/rails test test/controllers/books test/components test/lint`. Expected: PASS, including `test/lint/daisyui_v4_classes_test.rb`.
- [ ] **Step 9: Commit** with message `Book page: rank, score and list count; lists by weight`.

### Task 5: Browser test, full suite, lint

**Files:**
- Modify: `web-app/e2e/tests/books/book-detail.spec.ts`

**Interfaces:**
- Consumes: the `data-testid`s and `data-weight` attributes from Task 4. The dev database is production data, so assert structure and order, never counts or titles.

- [ ] **Step 1: Add three Playwright tests:**
  - "a ranked book shows its rank, score and list count": on `/book/war-and-peace`, `rank-stats` is visible with three `.stat-value`s. Clicking "see the lists" moves the URL to `#lists`, and `book-lists` is in the viewport.
  - "the lists card is heaviest first": on `/book/ulysses`, read `data-weight` from the visible `book-list-row`s. Treating empty as -1, the values never increase.
  - "lists past the 25th sit behind Show all": on `/book/ulysses`, exactly 25 rows are visible before clicking. Clicking the `Show all` summary reveals more than 25.
- [ ] **Step 2: Confirm port 3000 is this worktree's.** Run the AGENTS.md check: `pid=$(ss -ltnpH 'sport = :3000' | grep -oP 'pid=\K[0-9]+' | head -1); [ -n "$pid" ] && readlink /proc/$pid/cwd || echo "port 3000 is free"`. If another checkout holds it, stop and tell Shane; do not kill it. If the port is free: `yarn build:all`, then start `bin/rails server`.
- [ ] **Step 3: Run** `yarn test:e2e e2e/tests/books/book-detail.spec.ts`. Expected: PASS.
- [ ] **Step 4: Run** `bin/rails test` and `bundle exec standardrb`. Expected: green, no new warning lines in the test output, and no lint offences.
- [ ] **Step 5: Commit** with message `E2E: book page stats and lists card`.
