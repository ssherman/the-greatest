# Member Page Consistency Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Put every books account-menu page on one shared page shell (two shapes, one header, white panels), document it in a style guide, and lint against pages adding their own container.

**Architecture:** Three global ViewComponents — `PageComponent` (outer wrapper, `:wide` or `:narrow`), `PageHeaderComponent` (h1, description, slots), `PanelComponent` (the white surface) — replace hand-written wrappers page by page. Markup only: no controller, route, Stimulus or behaviour changes. A lint test stops views re-adding `container`.

**Tech Stack:** Rails 8, ViewComponent 4.25, daisyUI 5.7, Tailwind 4, Minitest, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-13-member-page-consistency-design.md` — read it first; this plan does not repeat its reasoning.

**Workspace:** run in a worktree created with the `EnterWorktree` tool (never `git worktree add`). Never commit to `main`. Copy the spec and this plan into the branch in Task 1's commit (both are uncommitted on `main` today).

## Global Constraints

- Components are global (no `Books::` namespace): `my_lists/*`, `members/show`, `developers/tokens`, `my_reviews`, `saved_searches`, `my/ranking_configurations` also render on music and games.
- Create components with `bin/rails generate view_component:component <Name> <args>` (generates the test file). Run from `web-app/`.
- The layout's `<main class="container mx-auto px-4 py-8">` owns width and padding. No page in scope may keep its own `container`, `px-*` page padding or `py-*` page padding.
- Narrow shape = `mx-auto max-w-3xl`. Wide shape = full layout width. Both: `space-y-8` between direct children.
- Panel = `card bg-base-100 border border-base-300 shadow-sm`. No `bg-base-200` surface may remain in any in-scope file.
- h1 = `text-3xl sm:text-4xl font-bold [overflow-wrap:anywhere]`; description = `mt-2 text-base-content/70`.
- On a wide page, item cards are the white surface (no panel around a card grid). Toolbars, tab strips, search/filter forms and bare lists of rows go in a panel. Only the header and pagination sit on the background. Recommendation reason text stays where it is.
- Do not restyle `Books::CardComponent`, `ListCardComponent`, `Books::ReadingGoals::GoalCardComponent`, or the `books/profiles/_dashboard` partial.
- Keep every existing `id`, `data-testid`, `data-controller`, `data-*-target`, `aria-*` attribute and turbo-stream target id. Move them onto the component that now owns the element (via html options) rather than dropping them.
- daisyUI 5 only; check anything unfamiliar against `docs/external-libraries/daisyui-llms.txt`. `test/lint/daisyui_v4_classes_test.rb` must stay green.
- Controller tests assert behaviour, never markup — do not add HTML/CSS assertions to controller tests.
- Before every commit: `bundle exec standardrb` clean.

## Review Focus

1. **Stimulus scope lost when an outer `<div>` becomes `PageComponent`.** `my_lists/show` (`user-list-completion`), `my_lists/edit` (three controllers), `books/reading_goals/show` (`books--reading-goal-state` + `data-tg-page-request` + values), `my_reviews/index` (check its outer div) carry controllers on the outer element; their targets must stay inside. Pinned by Task 1's attribute-passthrough test and the E2E runs in Tasks 4, 5.
2. **Turbo-stream targets in API tokens.** `developers/tokens/create.turbo_stream.erb` and `destroy.turbo_stream.erb` replace/remove elements by id; wrapping `_secret`/`_list` in panels must keep those ids on the replaced element. Pinned by `e2e/tests/books/member/developers-tokens.spec.ts` in Task 3.
3. **Cacheable, viewer-neutral pages.** `books/reading_goals/show`, public `my_lists/show`, public `saved_searches/show` are served from cache to every viewer; the components must not read the current user or session. Pinned by Task 1's "renders without a signed-in user" test.
4. **Long user-supplied titles** (list, goal, ranking, search names) must wrap, not overflow on phones. Pinned by Task 1's h1-wrap test.
5. **Exactly one `<main>` and one `<h1>` per page.** `recommendations/show` nests a second `<main>` inside the layout's; `my/ranking_configurations/index` switches the pitch heading between h1/h2. Fixed in Task 7; checked in the Task 9 visual pass.

---

### Task 1: The three components

**Files:**
- Create: `web-app/app/components/page_component.rb`, `page_component.html.erb` (or a `call` method — builder's choice)
- Create: `web-app/app/components/page_header_component.rb`, `page_header_component.html.erb`
- Create: `web-app/app/components/panel_component.rb`, `panel_component.html.erb`
- Test: `web-app/test/components/page_component_test.rb`, `page_header_component_test.rb`, `panel_component_test.rb`
- Add to branch: `docs/superpowers/specs/2026-12-13-member-page-consistency-design.md`

**Interfaces:**
- Produces:
  - `PageComponent.new(shape:, **html_options)` — `shape` is `:wide` or `:narrow`, anything else raises `ArgumentError`. Renders one `<div>` around `content`. `html_options` (e.g. `data:`, `id:`, `aria:`) pass straight through; a `class:` option is appended to the shape classes. Constant `PageComponent::SHAPE_CLASSES = {wide: "space-y-8", narrow: "mx-auto max-w-3xl space-y-8"}`.
  - `PageHeaderComponent.new(title:, description: nil)` with slots `renders_one :before_title` (back links), `renders_one :after_title` (bylines, extra lines under the title), `renders_one :actions` (buttons, right-aligned). Renders `<header class="flex flex-wrap items-start justify-between gap-4">`, left column holds before_title, the h1, description `<p>`, after_title; actions in `<div class="flex flex-wrap items-center gap-2">`.
  - `PanelComponent.new(title: nil, title_id: nil, padded: true, tag: :section, **html_options)`. Renders `tag` with `card bg-base-100 border border-base-300 shadow-sm` (+ appended `class:`). `padded: true` → content inside `div.card-body`, with `h2.card-title` (id = `title_id`) first when `title` is given. `padded: false` → content inside `div.overflow-x-auto` with no body padding (for tables); `title` is not allowed with `padded: false` (raise `ArgumentError`).

- [ ] **Step 1: Generate the components**

Run (from `web-app/`):
```bash
bin/rails generate view_component:component Page shape
bin/rails generate view_component:component PageHeader title description
bin/rails generate view_component:component Panel title
```
Expected: three `.rb`, three templates, three tests created.

- [ ] **Step 2: Write the failing tests**

`PageComponentTest` (`ViewComponent::TestCase`):
- `test "wide renders full width with vertical rhythm"` — `render_inline(PageComponent.new(shape: :wide)) { "x" }`; `assert_selector "div.space-y-8", text: "x"`; `assert_no_selector ".max-w-3xl"`.
- `test "narrow centers a 3xl column"` — `assert_selector "div.mx-auto.max-w-3xl.space-y-8"`.
- `test "never adds a container"` — for both shapes, `assert_no_selector ".container"`.
- `test "unknown shape raises"` — `assert_raises(ArgumentError) { PageComponent.new(shape: :medium) }`.
- `test "passes html options through"` — `PageComponent.new(shape: :wide, data: {controller: "user-list-completion", testid: "page"}, id: "p")`; `assert_selector "div#p[data-controller='user-list-completion'][data-testid='page']"`.
- `test "appends a class option"` — `class: "extra"` → `assert_selector "div.space-y-8.extra"`.

`PageHeaderComponentTest`:
- `test "renders the title as the only h1"` — `assert_selector "h1", count: 1, text: "Reading Goals"`.
- `test "title wraps long words"` — `assert_selector "h1.\\[overflow-wrap\\:anywhere\\]"`.
- `test "renders the description"` — `assert_selector "header p", text: "Track completed books"`; with no description, `assert_no_selector "header p"`.
- `test "renders slots"` — `with_before_title { "Back" }`, `with_after_title { "By Ann" }`, `with_actions { "New" }`; assert all three texts present, and `before_title` text appears before the h1 (compare `page.native.to_html` indices).
- `test "renders without a signed-in user"` — render with no session/user setup; no error.

`PanelComponentTest`:
- `test "renders a white bordered card"` — `assert_selector "section.card.bg-base-100.border.border-base-300.shadow-sm .card-body", text: "x"`.
- `test "renders a titled panel with an id for aria-labelledby"` — `title: "Upload", title_id: "upload"` → `assert_selector "h2#upload.card-title", text: "Upload"`.
- `test "unpadded panel wraps content for tables"` — `padded: false` → `assert_selector "section.card > div.overflow-x-auto"`; `assert_no_selector ".card-body"`.
- `test "unpadded panel refuses a title"` — `assert_raises(ArgumentError) { PanelComponent.new(title: "x", padded: false) }`.
- `test "custom tag and html options"` — `tag: :article, data: {testid: "member-pitch"}` → `assert_selector "article.card[data-testid='member-pitch']"`.
- `test "never uses base-200"` — `assert_no_selector ".bg-base-200"`.

- [ ] **Step 3: Run tests to verify they fail**

Run: `bin/rails test test/components/page_component_test.rb test/components/page_header_component_test.rb test/components/panel_component_test.rb`
Expected: FAIL (generated stubs do not render the classes / raise).

- [ ] **Step 4: Implement the three components to the Interfaces block above**

- [ ] **Step 5: Run tests to verify they pass**

Same command. Expected: all PASS. Then `bundle exec standardrb app/components test/components`.

- [ ] **Step 6: Commit**

```bash
git add web-app/app/components/page_component* web-app/app/components/page_header_component* web-app/app/components/panel_component* web-app/test/components/page_component_test.rb web-app/test/components/page_header_component_test.rb web-app/test/components/panel_component_test.rb docs/superpowers/specs/2026-12-13-member-page-consistency-design.md docs/superpowers/plans/2026-12-13-member-page-consistency.md
git commit -m "Add PageComponent, PageHeaderComponent and PanelComponent"
```

---

**Tasks 2–8 share one shape.** Each migrates a group of views onto the Task 1 components using the spec's "Page assignments" table for shapes. There is no new failing test (controller tests do not assert markup); the gate is: existing controller tests green, the listed E2E specs green, and a visual check of each page on `books.dev` (signed in; for pitches, also signed out / non-member). Per view:
1. Replace the outer wrapper with `render PageComponent.new(shape: ..., **attrs)` — moving any `data-*`/`id` from the old wrapper into `attrs`.
2. Replace the hand-written header with `PageHeaderComponent` (keep the exact title text; controller tests match h1 text).
3. Put every content block on a `PanelComponent` per the Global Constraints rule; tables use `padded: false` and lose their own `bg-base-100`.
4. Delete `container`, page-level `px-*`/`py-*`, and `bg-base-200`.

E2E runs need the app on port 3000 *from this worktree*: `yarn build:all`, `bin/rails server`, then the AGENTS.md port check before `yarn test:e2e <spec>`. If another checkout holds port 3000, stop and tell Shane.

### Task 2: Goodreads import

**Files:**
- Modify: `web-app/app/views/books/my/goodreads_imports/index.html.erb` (narrow), `show.html.erb` (wide)

**Interfaces:** Consumes Task 1 components.

- [ ] **Step 1:** Index: header via `PageHeaderComponent` (keep title and description). The three `<section aria-labelledby>` blocks become `PanelComponent.new(title:, title_id: "how-to-export" | "upload" | "past-imports")`; the imports table goes in an unpadded panel below its titled panel (or the titled panel holds the table directly with `overflow-x-auto` — builder's call, but no table on the background). The empty "You haven't imported anything yet." becomes a panel.
- [ ] **Step 2:** Show: back link in `before_title`; status line in `after_title` keeping `data-testid="import-status"`. Alerts stay as alerts (not panels). `stats` gets wrapped or kept as its own surface but must read white (it already uses `bg-base-100 border`; leave). Rows table in an unpadded panel; "No rows yet." in a panel; pagination below on the background.
- [ ] **Step 3:** Run `bin/rails test test/controllers/books/my/goodreads_imports_controller_test.rb` → PASS. Run `yarn test:e2e e2e/tests/books/account/goodreads-import.spec.ts` → PASS. Visual check both pages.
- [ ] **Step 4:** `bundle exec standardrb`; commit `"Goodreads import pages: page shell and panels"`.

### Task 3: Members and API tokens

**Files:**
- Modify: `web-app/app/views/members/show.html.erb` (narrow)
- Modify: `web-app/app/views/developers/tokens/index.html.erb` (narrow), `_secret.html.erb`, and `_list.html.erb` / `_form.html.erb` / `_connections.html.erb` where they render their own surface or sit on the background
- Check (do not break): `create.turbo_stream.erb`, `destroy.turbo_stream.erb`, `developers/connections/destroy.turbo_stream.erb`

- [ ] **Step 1:** Members: drop the nested container; `bg-base-200` cards → `PanelComponent.new(title: ...)`; the "What's here" h2 stays on the background as a section heading; the closing paragraph goes inside a panel or under the API panel (builder's call — not on the bare background).
- [ ] **Step 2:** Tokens: same shell. `_secret`'s card → `PanelComponent.new(tag: :div, data: {controller: "clipboard-copy", testid: "new-token", turbo_temporary: ...})` keeping every attribute it has today. Read each turbo-stream template and confirm the ids it targets still exist on the same element.
- [ ] **Step 3:** `bin/rails test test/controllers/members_controller_test.rb test/controllers/developers` → PASS. E2E: `e2e/tests/books/member/developers-tokens.spec.ts`, `e2e/tests/books/member/connected-apps.spec.ts`, `e2e/tests/books/account/developers.spec.ts`, `e2e/tests/books/account/membership.spec.ts` → PASS.
- [ ] **Step 4:** standardrb; commit `"Members and API tokens: page shell and white panels"`.

### Task 4: Reading goals and profile settings

**Files:**
- Modify: `web-app/app/views/books/my/reading_goals/index.html.erb` (wide), `new.html.erb`, `edit.html.erb` (narrow), `_form.html.erb`
- Modify: `web-app/app/views/books/reading_goals/show.html.erb` (wide; keep the Stimulus controller, `data-tg-page-request` and values on `PageComponent`)
- Modify: `web-app/app/views/books/my/profiles/settings.html.erb` (narrow), `preview.html.erb` (banner only; shell may wrap it as wide, dashboard partial untouched)

- [ ] **Step 1:** Index: the per-section empty state renders **inside** the `grid gap-4 lg:grid-cols-2` as a `PanelComponent`, so it takes one card's width. Section h2s stay on the background. "New Reading Goal" goes in the `actions` slot.
- [ ] **Step 2:** `_form`: its hand-written card → `PanelComponent`. new/edit: shell + header.
- [ ] **Step 3:** Public show: shell + header (owner byline in `after_title`, hidden Manage anchor in `actions` keeping its `data-books--reading-goal-state-target`). Any content currently on the background (description, dates, book lists) goes on panels per the rule; item cards stay as they are.
- [ ] **Step 4:** Profile settings: shell + header; settings form in a panel; keep `data-testid="profile-settings-notice"` alert.
- [ ] **Step 5:** `bin/rails test test/controllers/books/my test/controllers/books/reading_goals_controller_test.rb test/controllers/books/reading_goal_state_controller_test.rb test/controllers/books/profiles_controller_test.rb` → PASS. E2E: `reading-goals.spec.ts`, `profile.spec.ts` (account) → PASS.
- [ ] **Step 6:** standardrb; commit `"Reading goals and profile settings: page shell and panels"`.

### Task 5: My Lists and My Reviews

**Files:**
- Modify: `web-app/app/views/my_lists/index.html.erb`, `show.html.erb` (wide), `edit.html.erb` (narrow)
- Modify: `web-app/app/views/my_reviews/index.html.erb` (wide)

- [ ] **Step 1:** Drop the nested containers; move each outer element's `data-controller` and values to `PageComponent`. Index gets a description line (wording is the builder's; short and plain).
- [ ] **Step 2:** `my_lists/show`: back link → `before_title` (keep `data-testid="back-to-lists"`), owner byline → `after_title` (keep `list-owner`). The sort/view/edit toolbar (`data-testid="list-toolbar"`) goes in its own panel above the items. h1 text stays `@list.name`.
- [ ] **Step 3:** `my_reviews/index`: description line; profile strip, tabs and search/sort/filter controls in one panel; the bare `<ul>` of review rows in a panel; pagination on the background.
- [ ] **Step 4:** `bin/rails test test/controllers/my_lists_controller_test.rb test/controllers/my_reviews_controller_test.rb` → PASS. E2E: `my-lists.spec.ts`, `edit-list.spec.ts`, `my-reviews.spec.ts`, `public-list.spec.ts` → PASS.
- [ ] **Step 5:** standardrb; commit `"My Lists and My Reviews: page shell and panels"`.

### Task 6: My Rankings

**Files:**
- Modify: `web-app/app/views/my/ranking_configurations/index.html.erb` (wide), `show.html.erb`, `edit.html.erb`, `new.html.erb`, `choose_kind.html.erb` (narrow; replace `max-w-2xl`), `lists/index.html.erb` (wide; drop `max-w-4xl`)
- Modify: `web-app/app/views/my/ranking_configurations/books/_pitch.html.erb` (`bg-base-200` → `PanelComponent`, keep `data-testid="rankings-pitch"`), `_pitch.html.erb`, `_notice.html.erb` only if they render their own surface

- [ ] **Step 1:** Index: the inline `article.card` list stays (it already matches the panel classes) — swap to `PanelComponent.new(tag: :article)` so it can't drift. "No rankings yet" empty state → panel. The pitch keeps its h1/h2 switch.
- [ ] **Step 2:** show/edit/new/choose_kind/lists: shell + header + panels per the rule. Keep `[overflow-wrap:anywhere]` titles (the header provides it).
- [ ] **Step 3:** `bin/rails test test/controllers/my` → PASS. E2E: `ranking-configurations.spec.ts` (member), `ranking-configurations-pitch.spec.ts`, `ranking-configurations-read-only.spec.ts`, and `rankings-csv-export.spec.ts` in both `account/` and `member/` → PASS.
- [ ] **Step 4:** standardrb; commit `"My Rankings: page shell and panels"`.

### Task 7: Saved searches and recommendations

**Files:**
- Modify: `web-app/app/views/saved_searches/index.html.erb`, `show.html.erb` (wide); `new.html.erb`, `edit.html.erb`, `intro.html.erb` (narrow); `_form.html.erb` if it renders its own surface
- Modify: `web-app/app/views/recommendations/show.html.erb`, `wizard.html.erb` (wide); `settings.html.erb` (narrow)
- Modify: `web-app/app/views/recommendations/books/_pitch.html.erb`, `_member_pitch.html.erb`, `_side_panel.html.erb`, `_step_1.html.erb`–`_step_4.html.erb`, `_settings_form.html.erb` / `_search_form.html.erb` where they render a surface

- [ ] **Step 1:** Saved searches index: description — "Build a search the quick filters can't express, and keep it to run again." (or close; drawn from `intro.html.erb`). Inline card links gain `border border-base-300` to match panels. Empty state → panel. Pagination on the background.
- [ ] **Step 2:** Saved search show: back link/byline into slots (keep `back-to-searches`, `search-owner`); Edit/Delete/CSV row in a panel; active filters in that panel or their own; results grid unchanged.
- [ ] **Step 3:** new/edit/intro: narrow shell; form in a panel. Check the criteria form at 768px; if it is cramped, make new/edit wide and note it in the commit message.
- [ ] **Step 4:** Recommendations show: drop the nested container; change the inner `<main class="flex-1 min-w-0">` to a `<div>` (the layout already has the `<main>`); keep the two-column flex and `data-testid`s. `_side_panel`'s two `bg-base-200` sections → `PanelComponent.new(title:)`. `_member_pitch` → `PanelComponent` keeping `data-testid="member-pitch"` and its top margin. `_pitch` (signed-out page) → narrow shell, its card → panel.
- [ ] **Step 5:** Wizard: drop the nested container; keep its centered header (can stay hand-written, but its h1 uses the Global Constraints h1 classes); each step's `bg-base-200` card → panel; headings/lists/forms currently on the background go in panels. Settings: narrow shell, form in a panel.
- [ ] **Step 6:** `bin/rails test test/controllers/saved_searches_controller_test.rb test/controllers/recommendations_controller_test.rb test/controllers/saved_searches` → PASS. E2E: `saved_searches_write.spec.ts`, `saved-search-csv-export.spec.ts`, `recommendations.spec.ts` (member), `recommendations-locked.spec.ts`, `recommendations-pitch.spec.ts` → PASS.
- [ ] **Step 7:** standardrb; commit `"Saved searches and recommendations: page shell and white panels"`.

### Task 8: Container lint test

**Files:**
- Create: `web-app/test/lint/page_container_test.rb`

**Interfaces:** none.

- [ ] **Step 1: Write the test**, modelled on `test/lint/daisyui_v4_classes_test.rb` (copy its class-attribute scan and comment stripping; do not modify that file). Class `PageContainerTest < ActiveSupport::TestCase`.
  - Scans `app/views/**` and `app/components/**`, excluding `app/views/layouts/**`, `app/views/admin/**`, `app/components/admin/**`.
  - Offence: the whole class token `container` in a class value (`autocomplete-container` and `@container` are not offences — whole-token match).
  - `EXEMPT = {"app/components/footer_component.html.erb" => "renders outside <main>, so it needs its own container"}` — permanent, with the reason.
  - `ALLOWLIST` = the files still offending after Tasks 2–7. Expected 26: `app/views/games/{categories/show,default/index,games/show,ranked_items/index,searches/index}.html.erb`, `app/views/movies/default/index.html.erb`, the 16 `app/views/music/**` files, `app/views/list_submissions/{new,thanks}.html.erb`, `app/views/membership/{show,thanks}.html.erb`. Build it from the scan output, not this list; if any in-scope file shows up, go back and fix it rather than allowlisting it.
  - `test "no page adds its own container outside the allowlist"` — failure message names the files and says: use `PageComponent` (see `docs/guides/style-guide.md`); the layout's `<main>` already provides the container; do not add an allowlist entry.
  - `test "allowlist has no stale entries"` — failure says which entry to delete.
  - Header comment: the allowlist exists to shrink; music/games pages are a later pass.
- [ ] **Step 2:** Prove it bites: temporarily add `class="container mx-auto"` to `app/views/members/show.html.erb`, run `bin/rails test test/lint/page_container_test.rb` → FAIL naming that file; revert.
- [ ] **Step 3:** Run it clean → PASS. Run `bin/rails test test/lint` → PASS.
- [ ] **Step 4:** standardrb; commit `"Lint: pages must not add their own container"`.

### Task 9: Style guide, pointers, and full verification

**Files:**
- Create: `docs/guides/style-guide.md`
- Modify: `docs/manifest.yml` (new entry, sorted by path, among the `docs/guides/` entries: `domains: [shared]`, `kind: guide`)
- Modify: `AGENTS.md` (Frontend section, one line)
- Modify: `.claude/agents/ui-engineer.md` (Primary References list, one line)

- [ ] **Step 1: Write `docs/guides/style-guide.md`.** Covers, briefly: the two shapes and the rule for choosing (grid/table of items → wide; form or prose → narrow); the three components with one short ERB example each, including slots and `padded: false`; white panels always — no content on the page background except the header and pagination; empty states as panels (inside the grid on grid pages); toolbars/filters in a panel above items; primary action in the header's `actions` slot; never add `container` (the layout owns it) and the lint test that enforces it; where the existing item cards fit; pointer to `docs/external-libraries/daisyui-llms.txt`. Note that music and games have not been brought onto it yet. Run the `avoid-ai-writing` skill over it.
- [ ] **Step 2:** Manifest entry; AGENTS.md Frontend line: "New or changed pages use `PageComponent`, `PageHeaderComponent` and `PanelComponent`; see `docs/guides/style-guide.md`."; same pointer in `ui-engineer.md`.
- [ ] **Step 3:** `bin/rails test test/lint/docs_manifest_test.rb` → PASS.
- [ ] **Step 4: Full verification.** From `web-app/`: `bin/rails test` → PASS with no new warning lines; `bundle exec standardrb` → clean; `bin/rails test:system` → PASS. Re-run every E2E spec listed in Tasks 2–7 in one go → PASS.
- [ ] **Step 5: Visual pass on books.** Every page in the spec's assignment table, signed in as a member; the pitch pages (`/my/rankings`, `/recommendations`, `/searches` intro) also as non-member/signed-out. Check: one `<main>`, one `<h1>`, nothing on the background except header and pagination, narrow pages centered, empty states one card wide on grid pages, long titles wrap at 375px width.
- [ ] **Step 6: Music and games smoke check.** Load `/my/lists`, a list show page, `/members`, `/developers/tokens`, `/my/reviews`, `/searches`, `/my/rankings` on each of music and games (where routed). Bar: renders, no error, nothing obviously broken. No polish.
- [ ] **Step 7:** Commit `"Style guide for page layout; point AGENTS.md and the UI agent at it"`. Do not push or open a PR without asking Shane.
