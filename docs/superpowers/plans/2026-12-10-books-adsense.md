# Google AdSense on the Books Site Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Serve Google AdSense on public books browsing pages to non-members only: Auto ads (anchor,
vignette, ad intents) plus one full-width grid ad row. Members never load ad code, and Turbo Drive
stays on, with a timed real page load for non-members.

**Architecture:** Pages are edge-cached and identical for everyone, so the server only marks *which
pages* may carry ads (`<body data-tg-ads-page="1">`) and renders site-wide ad config in a `<meta>`.
A body-level Stimulus controller decides *who* sees ads, in the browser, from the existing cached
user state. It loads `adsbygoogle.js` at most once per document, and turns a non-member's link click
into a real navigation once *T* has passed since AdSense last loaded. A slot controller fills the
grid ad row.

**Tech Stack:** Rails 8, Turbo Drive (`@hotwired/turbo`), Stimulus, ViewComponent, Tailwind 4 +
daisyUI 5, Minitest + Mocha, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-10-books-adsense-design.md`

## Global Constraints

- Books domain only. Only `layouts/books/application.html.erb` renders the ad config and page marker.
- Publisher id `ca-pub-2193700692946691`. ads.txt line: `google.com, pub-2193700692946691, DIRECT, f08c47fec0942fa0`.
- Script URL `https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js?client=ca-pub-2193700692946691`, `async`, `crossorigin="anonymous"`.
- *T* default **180 seconds** (`BOOKS_ADS_REAL_LOAD_AFTER_SECONDS`). `0` means every non-member click is a real load.
- Production: ads only when `BOOKS_ADS_ENABLED=1` (the kill switch). Outside production: only when the `tg_ads_dev=1` cookie is present (used by E2E). Production ignores that cookie.
- Members never load AdSense. When membership is unknown or the cached state is stale, do not load ads.
- **Never on membership pages** (`/membership`, `/membership/thanks`, `/members`, checkout, donate, portal), `/my/*`, profiles, reading goals, Goodreads import, list submission, contact, sign-in, `/recommendations`, `/user_lists/:id`, `/developers`, the privacy and deletion policies, admin, the API or error pages.
- At most one grid ad row per page: after the 60th book (`index == 59`). No timers, no re-pushing a filled `<ins>`, no `display:none` on a loaded unit.
- Lint with `bundle exec standardrb`. Don't use the removed daisyUI v4 classes (AGENTS.md list). Use generators for controllers and components (`bin/rails generate view_component:component …`).
- E2E: before `yarn test:e2e`, confirm port 3000 belongs to this worktree (AGENTS.md snippet). If it doesn't, stop and tell the user.

## Review Focus

1. **A member whose cached state is missing or stale** (first page after sign-in, right after checkout) must load no AdSense. *Test:* Task 4, `member/ads.spec.ts` "member with an empty state cache loads no ad code".
2. **Back/forward to a page whose ad row was filled** must not push a filled `<ins>` again ("All 'ins' elements … already have ads"), and Turbo's cached preview must not load or push. *Test:* Task 5, `ads.spec.ts` "back navigation does not re-push a filled slot".
3. **Many soft navigations in one document** must load the AdSense script once. *Test:* Task 4, `ads.spec.ts` "AdSense loads once across soft navigations".
4. **A soft visit from an ad page to a page with no ads** (e.g. the nav's Membership link) must not run there with ad code live. *Test:* Task 4, `ads.spec.ts` "leaving an ad page for a no-ad page is a real load".
5. **A grid page with no ads** (e.g. reading goals) or fewer than 60 books renders no ad row. *Test:* Task 5, component tests.

---

### Task 1: Ad config, kill switch and the page marker

**Files:**
- Create: `web-app/config/initializers/books_ads.rb`
- Create: `web-app/app/controllers/concerns/ad_eligible.rb`
- Create: `web-app/app/helpers/books/ads_helper.rb`
- Create: `web-app/app/views/layouts/books/_ads_config.html.erb`
- Modify: `web-app/app/controllers/application_controller.rb` (include `AdEligible`)
- Modify: `web-app/app/controllers/books/ranked_items_controller.rb` (`ads_eligible only: :index`)
- Modify: `web-app/app/views/layouts/books/application.html.erb` (head partial, body attribute, `books--ads` in body `data-controller`)
- Test: `web-app/test/controllers/books/layout_test.rb`

**Interfaces:**
- Produces:
  - `Rails.application.config.x.books_ads`, an `OrderedOptions` with:
    - `enabled` (Bool, `ENV["BOOKS_ADS_ENABLED"] == "1"`)
    - `client` (`"ca-pub-2193700692946691"`)
    - `script_url` (`"https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js"`)
    - `grid_slot` (`ENV["BOOKS_ADS_GRID_SLOT"].presence`, or `"0000000000"` outside production)
    - `real_load_after_seconds` (Integer, `ENV.fetch("BOOKS_ADS_REAL_LOAD_AFTER_SECONDS", "180")`)
  - The class macro `ads_eligible(**before_action_options)`, and `ads_eligible_page?` (a helper_method, default `false`), from `AdEligible`.
  - `books_ads_active?` and `books_ads_page?` (`active && ads_eligible_page?`) in `Books::AdsHelper`.
  - In the DOM:
    - `<meta name="tg-ads-config" data-client data-script-url data-grid-slot data-real-load-after-ms>` in `<head>`, rendered only when `books_ads_active?`.
    - `<body data-tg-ads-page="1">`, only when `books_ads_page?`.
    - `books--ads` as the last token of the body's `data-controller`.

- [ ] **Step 1: Write the failing tests** in `layout_test.rb`:
  - `"no ad config or page marker by default outside production"`: `get "/"`. Assert `meta[name=tg-ads-config]` count 0 and `body[data-tg-ads-page]` count 0.
  - `"the tg_ads_dev cookie turns ads on outside production"`: `cookies["tg_ads_dev"] = "1"`, then `get "/"`.
    - Assert the meta has `data-client="ca-pub-2193700692946691"` and `data-real-load-after-ms="180000"`.
    - Assert `body[data-tg-ads-page="1"]`.
  - `"production follows BOOKS_ADS_ENABLED and ignores the dev cookie"`:
    - Stub `Rails.env.production?` true and set the cookie, with `config.x.books_ads.enabled` set to false (restore in `ensure`). Assert there is no meta.
    - Then set it to true. Assert the meta is present.
  - `"the body runs the books--ads controller"`: assert `body[data-controller~="books--ads"]`.
- [ ] **Step 2: Run** `bin/rails test test/controllers/books/layout_test.rb`. Expected: the 4 new tests FAIL.
- [ ] **Step 3: Implement the files listed above.** `books_ads_active?` is `Rails.env.production? ? config.enabled : cookies["tg_ads_dev"] == "1"`. The ad-config partial renders after the GA partial in `<head>`.
- [ ] **Step 4: Run** the same test file, then `bin/rails test test/controllers/books/`. Expected: PASS.
- [ ] **Step 5: Commit:** "Books ads: config, kill switch and page marker".

### Task 2: Mark the eligible pages

**Files:**
- Modify: add `ads_eligible only: [...]` to:
  - `Books::DefaultController` (`:rankings`)
  - `Books::BrowseController` (`:categories, :countries`)
  - `Books::ListsController` (`:index, :show, :users_favorites`)
  - `Books::BooksController` (`:show, :similar`)
  - `Books::AuthorsController` (`:show, :all_books`)
  - `Books::Authors::RankedItemsController` (`:index`)
  - `Books::GlobalCanonController` (`:show`)
  - `Books::RankingArchivesController` (`:index, :show`)
  - `Books::SearchesController` (`:index`)
  - `SavedSearchesController` (`:show`)
  - `NewsPostsController` (`:index, :show`)

  The last two are shared controllers. The marker only renders in the books layout.
- Create: `web-app/test/integration/books/ad_eligibility_test.rb`

**Interfaces:**
- Consumes: `ads_eligible` and `body[data-tg-ads-page]` from Task 1.

- [ ] **Step 1: Write the failing test.** Host `dev-new.thegreatestbooks.org`, with `cookies["tg_ads_dev"] = "1"` in setup.
  - `"public browsing pages carry the ad marker"`: one `get` per eligible action, following redirects. Take real fixture slugs and ids from the existing controller tests. Assert `body[data-tg-ads-page="1"]` on each.
  - `"task and membership pages never carry the ad marker"`: for each path, assert `body[data-tg-ads-page]` count 0:
    - signed out: `/membership`, `/privacy_policy`, `/deletion_policy`, `/developers`, `/lists/new`, `/user_lists/:id` (a public list fixture), `/reading_goals/:id`, `/profiles/:id`
    - signed in with `sign_in_as(user, stub_auth: true)`: `/members` (a member fixture), `/membership/thanks`, `/my/profile`, `/my/reading-goals`, `/my/goodreads-import`, `/recommendations`
- [ ] **Step 2: Run** `bin/rails test test/integration/books/ad_eligibility_test.rb`. Expected: the eligible test FAILS for every action except `/`, and the ineligible test PASSES.
- [ ] **Step 3: Add the `ads_eligible` lines.**
- [ ] **Step 4: Run** the test file, then `bin/rails test test/controllers/`. Expected: PASS.
- [ ] **Step 5: Commit:** "Books ads: mark public browsing pages eligible".

### Task 3: ads.txt and the GA4 consent default

**Files:**
- Create (generator): `bin/rails generate controller books/ads_txt --skip-routes --no-helper --no-assets`, giving `web-app/app/controllers/books/ads_txt_controller.rb` (`show`)
- Modify: `web-app/config/routes.rb`. Inside the books `DomainConstraint` block: `get "ads.txt", to: "books/ads_txt#show", as: :books_ads_txt, format: false`
- Modify: `web-app/app/views/layouts/books/_google_analytics.html.erb`
- Test: `web-app/test/controllers/books/ads_txt_controller_test.rb`, `web-app/test/controllers/books/layout_test.rb`

**Interfaces:**
- Consumes: `config.x.books_ads.client` (derive `pub-…` by dropping `ca-`).

- [ ] **Step 1: Write the failing tests.**
  - `ads_txt_controller_test.rb`:
    - `"serves the AdSense line on the books host"`: 200, `text/plain`, body exactly `"google.com, pub-2193700692946691, DIRECT, f08c47fec0942fa0\n"`.
    - `"is not served on the music host"`: `host! "dev.thegreatestmusic.org"`, then `get "/ads.txt"`. Assert 404.
  - `layout_test.rb`, under production, `"GA4 sets the consent default before config"`:
    - `body.index("gtag('consent', 'default'") < body.index("gtag('config', 'G-NNXC2XRY9X')")`.
    - The body includes `'GB'`, `'CH'`, `'DE'`, `'NO'` and `wait_for_update`.
    - `head script[data-turbo-track="reload"]` exists for the inline script.
- [ ] **Step 2: Run** both files. Expected: the new tests FAIL.
- [ ] **Step 3: Implement.**
  - Controller: `render plain:` with `expires_in 1.day, public: true`. There must be no `public/ads.txt`, since every domain serves `public/`.
  - Partial: directly after `function gtag(){…}`, add `gtag('consent', 'default', {ad_storage: 'denied', ad_user_data: 'denied', ad_personalization: 'denied', analytics_storage: 'denied', region: [EU27 + 'IS','LI','NO','GB','CH'], wait_for_update: 500});`.
  - Add `data-turbo-track="reload"` to the inline `<script>`.
  - Update the partial's comment: the consent default is now in place.
- [ ] **Step 4: Run** both files, then `bin/rails test test/integration/`. Expected: PASS. If `unused_framework_endpoints_test`/`sitemap_consistency_test` complain about the new route, fix it per their messages.
- [ ] **Step 5: Commit:** "Books ads: ads.txt on the books host, GA4 consent default".

### Task 4: Who sees ads, loading AdSense once, and the timed real load

**Files:**
- Create: `web-app/app/javascript/controllers/books/ads/policy.js` (pure functions)
- Create: `web-app/app/javascript/controllers/books/ads/runtime.js` (per-document shared state and document listeners)
- Create: `web-app/app/javascript/controllers/books/ads_controller.js` (identifier `books--ads`, on `<body>`)
- Modify: `web-app/app/javascript/manifests/books_web.js` (register `books--ads`)
- Modify: `web-app/app/views/layouts/books/application.html.erb` (append `books--ads` as the last token of the body `data-controller`; moved here from Task 1 so the Stimulus manifest lint stays green), `web-app/test/controllers/books/layout_test.rb` (`"the body runs the books--ads controller"`), and the exact data-controller string in `web-app/test/controllers/my_lists_controller_test.rb`
- Create: `web-app/e2e/helpers/ads.ts`
- Create: `web-app/e2e/tests/books/ads.spec.ts`, `web-app/e2e/tests/books/account/ads.spec.ts`, `web-app/e2e/tests/books/member/ads.spec.ts`

**Interfaces:**
- Consumes: the meta and body attributes from Task 1. On the `user-list-state` controller (`document.body`): `state()` (returns `{membership: {member}}` or null) and `isStale()`. Events `user-list-state:loaded|updated|cleared` and `auth:signout` on `window`. The `tg_uid` cookie.
- Produces:
  - `policy.js`:
    - `visitorDecision({ uid, state, stale }) -> "show" | "hide" | "wait"`. No uid gives `"show"`. Missing state or `stale` gives `"wait"`. `state.membership?.member` gives `"hide"`. Anything else gives `"show"`.
    - `shouldForceRealLoad({ decision, adsLoaded, lastLoadAt, now, thresholdMs }) -> boolean`. It is true only when `decision === "show" && adsLoaded && (lastLoadAt == null || now - lastLoadAt >= thresholdMs)`.
  - `runtime.js`:
    - `readConfig()` returns `{client, scriptUrl, gridSlot, realLoadAfterMs}` or null.
    - `setDecision(decision)`.
    - `allow(config)`: on the first call in a document, injects the script and writes `sessionStorage["tg:ads:last_load"] = Date.now()`. It then runs every queued `onAllowed` callback.
    - `onAllowed(callback)`: runs now if allowed, otherwise queues.
    - `adsLoaded()`.
    - Listeners registered once per document at module load:
      - `turbo:visit` remembers `event.detail.url`.
      - `turbo:click`: when `shouldForceRealLoad(...)`, call `event.preventDefault()`. Turbo then leaves the click to the browser.
      - `turbo:before-render`: when `adsLoaded()` and `event.detail.newBody.dataset.tgAdsPage !== "1"`, call `event.preventDefault()` and `window.location.assign(lastVisitUrl)`.

- [ ] **Step 1: Write `e2e/helpers/ads.ts`.**
  - `enableAds(context)` adds the cookie `tg_ads_dev=1` for the books host.
  - `stubAdSense(page, { fill = "filled" } = {})`:
    - Aborts every other `**/*googlesyndication.com/**` request.
    - Fulfils `**/pagead/js/adsbygoogle.js*` with a JS stub. The stub increments `window.__adsenseLoads` and replaces `window.adsbygoogle` with an object whose `push()`:
      - throws `"All 'ins' elements in the DOM with class=adsbygoogle already have ads in them"` when no unfilled `<ins>` remains;
      - otherwise marks the first `ins.adsbygoogle:not([data-adsbygoogle-status])` with `data-adsbygoogle-status="done"` and `data-ad-status=<fill>`;
      - and increments `window.__adsPushes`.
    - Returns a counter of script requests.
- [ ] **Step 2: Write the failing E2E tests.**
  - `ads.spec.ts` (signed out):
    - `"homepage loads AdSense with the publisher id"`: there is one request, and its URL contains `client=ca-pub-2193700692946691`.
    - `"no ad code without the dev cookie"`.
    - `"no ad code on /membership or /privacy_policy"`.
    - `"AdSense loads once across soft navigations"`: navigate home → `/lists` → `/authors` by clicking nav links. `__adsenseLoads === 1`.
    - `"clicks stay soft within T"`: set `window.__marker = 1`, click the Lists nav link, and the marker survives.
    - `"the first click after T is a real load"`: set `sessionStorage['tg:ads:last_load'] = Date.now() - 181000`, click, and the marker is gone.
    - `"leaving an ad page for a no-ad page is a real load"`: from home, click the nav Membership link (or another nav link to a page with no ads, if Membership is hidden when signed out). The marker is gone and the page made no AdSense request.
  - `account/ads.spec.ts` (signed-in non-member): `"a signed-in non-member gets ads on the homepage"`. Wait for the state to load.
  - `member/ads.spec.ts`:
    - `"a member loads no ad code"`: homepage, a book page, and three soft clicks give 0 requests.
    - `"member clicks stay soft after T"`: an old `last_load`, and the marker survives.
    - `"member with an empty state cache loads no ad code"`: remove `localStorage['tg:user_list_state:books']` via `addInitScript` before load. There are 0 requests.
- [ ] **Step 3: Confirm port 3000 is this worktree, then run** `yarn build:all && yarn test:e2e e2e/tests/books/ads.spec.ts e2e/tests/books/account/ads.spec.ts e2e/tests/books/member/ads.spec.ts`. Expected: the ad-loading tests FAIL. The "no ad code" tests may already pass.
- [ ] **Step 4: Implement `policy.js`, `runtime.js`, `ads_controller.js` and the manifest registration.**
  - In `ads_controller.js`, `connect()` returns early when there is no config, or during a Turbo preview (`document.documentElement.hasAttribute("data-turbo-preview")`).
  - Otherwise it computes the decision from `tg_uid` and the user-list-state controller. If that controller is not connected yet, treat it as no state.
  - It calls `setDecision`. When the page is eligible and the decision is `"show"`, it calls `allow(config)`.
  - On `"wait"`, it listens for `user-list-state:loaded|updated` and re-decides.
  - On `:cleared`/`auth:signout`, it re-decides.
  - It removes its listeners in `disconnect()`.
  - A header comment records *why*: Auto ads don't survive Turbo body swaps, and members must never download ad code.
- [ ] **Step 5: Re-run the E2E command.** Expected: PASS. Then `bin/rails test`. Expected: PASS with no new warnings.
- [ ] **Step 6: Commit:** "Books ads: client-side member check, single AdSense load, timed real loads".

### Task 5: The grid ad row

**Files:**
- Create (generator): `bin/rails generate view_component:component Books::AdRow index`, giving `web-app/app/components/books/ad_row_component.rb` plus `.html.erb` and its test
- Create: `web-app/app/javascript/controllers/books/ad_slot_controller.js` (identifier `books--ad-slot`). Register it in `manifests/books_web.js`.
- Modify: `web-app/app/assets/stylesheets/books/application.css`
- Modify: after each card, render `<%= render Books::AdRowComponent.new(index: index) %>` in:
  - `books/ranked_items/index`
  - `books/lists/show`
  - `books/authors/show`
  - `books/authors/all_books`
  - `books/global_canon/show`
  - `books/ranking_archives/show`
  - `books/books/similar`
  - `saved_searches/books/_results`
- Test: `web-app/test/components/books/ad_row_component_test.rb`, and add to `web-app/e2e/tests/books/ads.spec.ts` and `member/ads.spec.ts`

**Interfaces:**
- Consumes: `books_ads_page?` (Task 1), `config.x.books_ads.client` / `grid_slot`, and `onAllowed(callback)` from `runtime.js` (Task 4).
- Produces: `Books::AdRowComponent.new(index:)` with `AFTER_INDEX = 59`. It renders only when `helpers.books_ads_page? && index == AFTER_INDEX && grid_slot.present?`. Markup:
  - The wrapper is `div.tg-ad-row.col-span-full.hidden` with `data-controller="books--ad-slot"`, `data-turbo-temporary` and a small "Advertisement" label.
  - It holds an `ins.adsbygoogle` with `style="display:block"`, `data-ad-client`, `data-ad-slot`, `data-ad-format="auto"` and `data-full-width-responsive="true"`.
  - The wrapper reserves a `min-height` once revealed. The builder picks the values.

- [ ] **Step 1: Write the failing component tests.** Stub `books_ads_page?` on the test controller's helpers.
  - `"renders the ad row after the 60th book on an ad page"`: index 59 gives one `.tg-ad-row ins.adsbygoogle[data-ad-slot]`.
  - `"renders nothing at other positions"`: indexes 0, 58 and 60.
  - `"renders nothing on a page without ads"`: `books_ads_page?` is false at index 59 (reading goals, for example).
  - `"renders nothing without a grid slot"`.
- [ ] **Step 2: Add the failing E2E tests.**
  - `ads.spec.ts`:
    - `"one ad row appears after the 60th book and is filled"`: the row is visible. Its previous element sibling is the 60th card. `ins[data-adsbygoogle-status="done"]` is present. Exactly one row is visible.
    - `"an unfilled ad row collapses"`: `stubAdSense(page, {fill: "unfilled"})`. The row has a box height of 0 or is not visible.
    - `"back navigation does not re-push a filled slot"`: home, then soft-click a book, then `page.goBack()`. Collect `pageerror`/console errors: none contains "already have ads".
  - `member/ads.spec.ts`: `"members never see an ad row"`. On the homepage, `.tg-ad-row` is not visible.
- [ ] **Step 3: Run** `bin/rails test test/components/books/ad_row_component_test.rb` and the E2E specs. Expected: FAIL.
- [ ] **Step 4: Implement.**
  - The component, plus the renders in the 8 views.
  - `ad_slot_controller.js`, `connect()`:
    - Skip during a Turbo preview.
    - Otherwise use `onAllowed(() => { reveal the wrapper; push once only if the ins has no data-adsbygoogle-status })`.
  - CSS:
    - `ins.adsbygoogle[data-ad-status="unfilled"] { display: none !important; }`
    - `.tg-ad-row:has(ins.adsbygoogle[data-ad-status="unfilled"]) { display: none; }`
- [ ] **Step 5: Run** the component tests, all the books ads E2E specs and `bin/rails test`. Expected: PASS. Then `bundle exec standardrb`. Expected: no offenses.
- [ ] **Step 6: Commit:** "Books ads: one grid ad row after the 60th book".

### Task 6: Docs and launch steps

**Files:**
- Create: `docs/features/books-ads.md`. It covers:
  - what carries ads and why;
  - the member check;
  - the timed real load and how to tune *T*;
  - the kill switch, including the purge-cache note;
  - the dev cookie;
  - consent;
  - ads.txt.
- Modify: `docs/launch-todo.md`
  - §4, new **step 36, "AdSense dashboard and Privacy & messaging. Shane, in AdSense."** The settings from spec §5 and §6, verbatim:
    - Auto ads: anchor (bottom only, dynamic) and vignette (frequency 3 minutes, additional triggers off) on; in-page and side rails off; ad intents on.
    - Create the grid Display unit, put its id in `BOOKS_ADS_GRID_SLOT` (`sops secrets/.env.production`), merge.
    - Publish the European and US state messages and turn on both consent-mode settings.
    - Note that this changes the legacy site at once, and that this is intended.
  - §5.2: set `BOOKS_ADS_ENABLED=1` and merge. Purge the books cache. Check `https://thegreatestbooks.org/ads.txt`. Open a ranked page signed out and check the anchor shows. Open it as a member and check that no request goes to `googlesyndication.com`. Verify the spec's open questions in a real browser: the vignette fires on the forced real-load click (wait 3+ minutes, then click) and lands on the right URL, and the anchor returns on each real load.
  - §5.3:
    - After about two weeks, compare against the spec's baseline table and tune `BOOKS_ADS_REAL_LOAD_AFTER_SECONDS`.
    - Retire the legacy `in-content-ad-1` and `multiplex-sidebar` units.
- Modify: the `layouts/books/_google_analytics.html.erb` comment, if Task 3 left any "AdSense task" TODO wording.

- [ ] **Step 1: Write the doc and the launch-todo entries.**
- [ ] **Step 2: Run** `bin/rails test` and `bundle exec standardrb`. Expected: PASS.
- [ ] **Step 3: Commit:** "Books ads: feature doc and launch steps".
