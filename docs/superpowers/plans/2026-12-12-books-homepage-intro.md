# Books Homepage Intro Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the books homepage intro box with a wider, card-less intro: a pinned "NEW" banner linking to the launch news post, a "Ranking books since 2009" line, and a paragraph with the live list count and a link to `/rankings`.

**Architecture:** A new `Books::HomeIntroComponent` renders the banner and the intro text. The homepage view renders it in place of the current `@show_hero` card, banner above the h1. The live count comes from a new `RankedList.with_active_list` scope that `Services::RankingConfiguration::ExplainerData#active_lists_count` also uses, so the homepage and `/rankings` cannot disagree.

**Tech Stack:** Rails 8, ViewComponent, Minitest, Playwright, daisyUI 5 / Tailwind 4.

**Spec:** `docs/superpowers/specs/2026-12-12-books-homepage-intro-design.md`

## Global Constraints

- All Rails/yarn commands run from `web-app/`.
- Paragraph copy is exact: `We don't pick the greatest books ourselves. We combine {count} published lists from critics, authors and readers, and give more weight to the lists we trust more. Books that many good lists agree on rise to the top.` followed by the link `How the ranking works` to `books_rankings_path`. `{count}` uses `number_with_delimiter`.
- Banner copy is exact: badge `NEW`, then `The Greatest Books has been rebuilt.` then the link `See what changed` to `news_post_path("the-new-greatest-books-is-here")`. Hard-coded slug; never "newest post"; no expiry.
- Line under the h1 is exact: `Ranking books since 2009`.
- No link to `my_ranking_configurations_path` anywhere in the intro.
- Intro text column is `max-w-5xl mx-auto`, centered, no card border/background.
- Only the unfiltered first page shows any of this (`@show_hero`); filtered, paged, `rc/`, and collection pages are unchanged.
- daisyUI 5 classes only; consult `docs/external-libraries/daisyui-llms.txt`. The badge carries the word `NEW`, so it does not rely on color.
- Generate the component with `bin/rails generate view_component:component` (not hand-created).
- Lint with `bundle exec standardrb`; never brakeman.

## Review Focus

1. Paged, filtered, `rc/` and collection pages must show neither the banner nor the intro. Pinned by the E2E test in Task 3 (`/page/2`) and the existing `collections_controller_test.rb:84` `show_hero` assertion.
2. An inactive (unapproved/archived) list in the default ranking must not be counted on the homepage. Pinned by the scope test in Task 1.
3. The homepage and `/rankings` must show the same count. Pinned by Task 1 routing both through one scope; the component test in Task 2 asserts against the scope.
4. The banner link must be a relative path so it works on both `new.` and the apex hostname. Pinned by the component test's exact `href` assertion in Task 2.
5. A ranking with zero active lists must still render (shows `0`), not raise. Pinned by a component test in Task 2.

---

### Task 1: `RankedList.with_active_list` scope, used by ExplainerData

**Files:**
- Modify: `web-app/app/models/ranked_list.rb`
- Modify: `web-app/app/lib/services/ranking_configuration/explainer_data.rb` (`active_lists_count`, ~line 90)
- Test: `web-app/test/models/ranked_list_test.rb`

**Interfaces:**
- Produces: `RankedList.with_active_list` → `ActiveRecord::Relation` of ranked lists whose `list.status` is `active`. Equivalent to `joins(:list).where(lists: {status: :active})`.

- [ ] **Step 1: Write the failing test** in `test/models/ranked_list_test.rb`:

```ruby
test "with_active_list keeps ranked lists whose list is active and drops the rest" do
  config = ranking_configurations(:books_global)
  inactive = ::Books::List.create!(name: "Inactive Scope List", status: :approved)
  inactive_ranked = RankedList.create!(list: inactive, ranking_configuration: config)

  scoped = config.ranked_lists.with_active_list

  refute_includes scoped, inactive_ranked
  assert(scoped.all? { |ranked_list| ranked_list.list.active? })
end
```

Check `test/fixtures/lists.yml` that `books_list` (used by `books_ranked_list`) is `status: active`; if not, also assert inclusion of a ranked list you create on an active list.

- [ ] **Step 2: Run it to verify it fails**

Run: `bin/rails test test/models/ranked_list_test.rb`
Expected: FAIL, `NoMethodError: undefined method 'with_active_list'`.

- [ ] **Step 3: Add `scope :with_active_list` to `RankedList`, and change `ExplainerData#active_lists_count` to `configurations.sum { |config| config.ranked_lists.with_active_list.count }`.**

- [ ] **Step 4: Run the model test and the existing explainer test**

Run: `bin/rails test test/models/ranked_list_test.rb test/lib/services/ranking_configuration/explainer_data_test.rb`
Expected: PASS (the explainer's `active_lists_count` test at ~line 165 still passes unchanged).

- [ ] **Step 5: Commit**

```bash
git add web-app/app/models/ranked_list.rb web-app/app/lib/services/ranking_configuration/explainer_data.rb web-app/test/models/ranked_list_test.rb
git commit -m "Add RankedList.with_active_list and use it for the /rankings list count"
```

### Task 2: `Books::HomeIntroComponent`

**Files:**
- Create (via generator): `web-app/app/components/books/home_intro_component.rb`, `.html.erb`, `web-app/test/components/books/home_intro_component_test.rb`

**Interfaces:**
- Consumes: `RankedList.with_active_list` (Task 1).
- Produces: `Books::HomeIntroComponent.new(ranking_configuration:, part:)`, where `part` is `:banner` (the pill above the h1) or `:intro` (the since-2009 line and paragraph below it). One component with a `part:` argument because the two pieces sit on either side of the h1, which the view renders on every page. Public reader: `lists_count` → `Integer`.

- [ ] **Step 1: Generate**

Run: `bin/rails generate view_component:component Books::HomeIntro ranking_configuration part`
Expected: creates the three files above.

- [ ] **Step 2: Write the failing tests** in `test/components/books/home_intro_component_test.rb` (`class Books::HomeIntroComponentTest < ViewComponent::TestCase`):

```ruby
setup { @config = ranking_configurations(:books_global) }

test "banner links to the launch post with a relative path" do
  render_inline(Books::HomeIntroComponent.new(ranking_configuration: @config, part: :banner))

  assert_text "NEW"
  assert_text "The Greatest Books has been rebuilt."
  assert_link "See what changed", href: "/news/the-new-greatest-books-is-here"
end

test "intro shows the since-2009 line, the live list count, and the rankings link" do
  expected = @config.ranked_lists.with_active_list.count
  render_inline(Books::HomeIntroComponent.new(ranking_configuration: @config, part: :intro))

  assert_text "Ranking books since 2009"
  assert_text "We combine #{expected} published lists from critics, authors and readers"
  assert_link "How the ranking works", href: "/rankings"
  assert_no_selector "a[href$='/my/rankings']"
end

test "intro renders 0 when the ranking has no active lists" do
  RankedList.where(ranking_configuration: @config).delete_all
  render_inline(Books::HomeIntroComponent.new(ranking_configuration: @config, part: :intro))

  assert_text "We combine 0 published lists"
end

test "rejects an unknown part" do
  assert_raises(ArgumentError) { Books::HomeIntroComponent.new(ranking_configuration: @config, part: :footer) }
end
```

If `news_post_path` / `books_rankings_path` need a books host in component tests, set `with_request_url "/", host: <books test host>` the way other books component tests do (grep `with_request_url` under `test/components/books/`).

- [ ] **Step 3: Run to verify they fail**

Run: `bin/rails test test/components/books/home_intro_component_test.rb`
Expected: FAIL (generated template has no such text).

- [ ] **Step 4: Implement.** `initialize(ranking_configuration:, part:)` raises `ArgumentError` unless `part` is in `PARTS = %i[banner intro]`. `lists_count` memoizes `ranking_configuration.ranked_lists.with_active_list.count`. Template branches on `part`, using the exact copy from Global Constraints:
  - banner: a centered `w-fit mx-auto` rounded-full pill (`bg-base-100 border border-base-300`) with a daisyUI `badge` reading `NEW`, the sentence, and a `link link-primary` "See what changed".
  - intro: `Ranking books since 2009` as `text-center text-sm uppercase tracking-wider text-base-content/70 font-semibold`, then `<div class="max-w-5xl mx-auto text-center">` with the paragraph in `text-base sm:text-lg leading-relaxed text-base-content/80` and the inline `link link-primary font-medium` "How the ranking works".
  - Class-header comment: why the news slug is hard-coded (Shane wants it pinned to the launch post until he changes it by hand) and why the count goes through `with_active_list` (must match `/rankings`).

- [ ] **Step 5: Run to verify they pass**

Run: `bin/rails test test/components/books/home_intro_component_test.rb`
Expected: PASS, 4 tests.

- [ ] **Step 6: Commit**

```bash
git add web-app/app/components/books/home_intro_component.* web-app/test/components/books/home_intro_component_test.rb
git commit -m "Add Books::HomeIntroComponent for the homepage banner and intro"
```

### Task 3: Put it on the homepage, remove the old box, update E2E

**Files:**
- Modify: `web-app/app/views/books/ranked_items/index.html.erb:7-23`
- Modify: `web-app/e2e/tests/books/homepage.spec.ts:16-22`

**Interfaces:**
- Consumes: `Books::HomeIntroComponent.new(ranking_configuration: @ranking_configuration, part: :banner | :intro)` (Task 2).

- [ ] **Step 1: Replace the E2E hero test** with:

```ts
test('the intro links to the launch post and the rankings page, and page 2 has neither', async ({ page }) => {
  await page.goto('/');
  await expect(page.getByRole('link', { name: 'See what changed' })).toHaveAttribute('href', '/news/the-new-greatest-books-is-here');
  await expect(page.getByRole('link', { name: 'How the ranking works' })).toHaveAttribute('href', '/rankings');
  await expect(page.getByText('Ranking books since 2009')).toBeVisible();
  await expect(page.locator('a[href$="/my/rankings"]', { hasText: 'Build your own ranking' })).toHaveCount(0);

  await page.goto('/page/2');
  await expect(page.getByRole('link', { name: 'See what changed' })).toHaveCount(0);
  await expect(page.getByText('Ranking books since 2009')).toHaveCount(0);
});
```

- [ ] **Step 2: Edit the view.** Inside `<div class="space-y-8">`: render the `:banner` part before the h1 when `@show_hero`; delete the whole old `@show_hero` card (including the "Build your own ranking" link); render the `:intro` part right after the h1 when `@show_hero`. The `space-y-8` gap between banner, h1 and the since-2009 line is too large: wrap banner + h1 + intro in one `<div class="space-y-3">` (h1 always rendered, the other two only when `@show_hero`) so the outer `space-y-8` still separates the header block from the filter bar.

- [ ] **Step 3: Run the controller and full suites, and lint**

Run: `bin/rails test && bundle exec standardrb`
Expected: 0 failures, 0 errors, no new warning lines; standardrb clean.

- [ ] **Step 4: Run the E2E spec.** First confirm port 3000 belongs to this worktree (AGENTS.md snippet); if another checkout holds it, stop and tell Shane. Then `yarn build:all`, `bin/rails server` (background), and:

Run: `yarn test:e2e e2e/tests/books/homepage.spec.ts`
Expected: all tests pass.

- [ ] **Step 5: Look at it.** Screenshot `/` at desktop and ~390px mobile widths; check the banner wraps cleanly and the text column is wider than before. Stop only the server you started.

- [ ] **Step 6: Commit**

```bash
git add web-app/app/views/books/ranked_items/index.html.erb web-app/e2e/tests/books/homepage.spec.ts
git commit -m "Books homepage: new intro with launch-post banner, drop build-your-own link"
```
