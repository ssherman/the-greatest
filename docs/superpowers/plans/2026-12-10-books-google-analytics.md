# Books Google Analytics Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every production books page loads the GA4 tag for `G-NNXC2XRY9X`, and no other environment does.

**Architecture:** A books-only partial holds Google's standard gtag.js snippet. The books layout
renders it at the top of `<head>` when `Rails.env.production?`. There is no page-view JavaScript
of our own: GA4 Enhanced measurement's history-change detection counts Turbo Drive navigations.
The owner switches that on in the GA UI, recorded in the launch todo doc.

**Tech Stack:** Rails 8 ERB layout, Minitest integration tests, Mocha.

**Spec:** `docs/superpowers/specs/2026-12-10-books-google-analytics-design.md`

## Global Constraints

- Measurement ID is exactly `G-NNXC2XRY9X`. No GTM container (`GTM-KM9HBDJP`), no Universal
  Analytics (`UA-11479131-1`).
- Renders only when `Rails.env.production?` is true.
- The snippet sits inside `<head>`, never `<body>`: Turbo re-executes inline body scripts on every
  visit, which would re-run `gtag('config', …)`.
- No `turbo:load` / manual `page_view` code anywhere.
- Leave room for the AdSense task's `gtag('consent', 'default', …)`: nothing else may come between
  the partial's first line and `gtag('js', …)` that would make prepending a consent call awkward.
  In practice this means the partial is self-contained and comes first in `<head>`.
- Touch only the books layout. Music's and games' layouts are out of scope.

## Review Focus

1. **The snippet rendering in `<body>`, or twice.** Turbo would re-run it, or two `config` calls
   would double-count. Pinned by the `head script[src=…]` assertion with `count: 1` in Task 1.
2. **The tag firing in development or test.** It would pollute the production property, and E2E
   runs against development. Pinned by the "not rendered outside production" test in Task 1.
3. **Double page views on Turbo navigation.** A future "fix" adding `turbo:load` tracking on top of
   Enhanced measurement would count twice. No automated test can see GA; the partial's comment
   says why there is no page-view code, and the launch todo's Realtime check catches it.
4. **Enhanced measurement left off in GA.** Only landing pages would count. That is not code, so it
   is covered by launch-todo step 35 and the §5.2 Realtime check, both added in Task 1.
5. **A Content Security Policy enabled later** would silently block `googletagmanager.com`. No CSP
   is active today (`config/initializers/content_security_policy.rb` is all comments). The
   partial's comment names it, so whoever enables a CSP sees it.

---

### Task 1: GA4 tag in the books layout, production only

**Files:**
- Create: `web-app/app/views/layouts/books/_google_analytics.html.erb`
- Modify: `web-app/app/views/layouts/books/application.html.erb` (top of `<head>`, line 4)
- Test: `web-app/test/controllers/books/layout_test.rb`
- Modify: `docs/launch-todo.md` (§4 new step 35, §5.2 new bullet)

**Interfaces:**
- Consumes: nothing.
- Produces: partial `layouts/books/google_analytics`, no locals. The AdSense task will put its
  consent default in front of it.

- [ ] **Step 1: Write the failing tests** in `test/controllers/books/layout_test.rb` (existing
  `Books::LayoutTest`, host already `dev-new.thegreatestbooks.org`):

```ruby
GTAG_SRC = "https://www.googletagmanager.com/gtag/js?id=G-NNXC2XRY9X"

test "production loads the GA4 tag once, in the head" do
  Rails.env.stubs(:production?).returns(true)

  get "/"

  assert_response :success
  assert_select "head script[src=?]", GTAG_SRC, count: 1
  assert_select "body script[src=?]", GTAG_SRC, count: 0
  assert_includes response.body, "gtag('config', 'G-NNXC2XRY9X')"
end

test "the GA4 tag is not rendered outside production" do
  get "/"

  assert_response :success
  assert_select "script[src*=?]", "googletagmanager.com", count: 0
end
```

- [ ] **Step 2: Run them; the production test fails**

Run: `bin/rails test test/controllers/books/layout_test.rb`
Expected: "production loads the GA4 tag…" FAILS (expected 1 element, found 0); the other passes.

- [ ] **Step 3: Create the partial** `app/views/layouts/books/_google_analytics.html.erb`. Open it
  with an ERB comment that says: GA4 property for thegreatestbooks.org (the legacy site fed the
  same property through GTM); there is deliberately no page-view code because Enhanced
  measurement's "page changes based on browser history events" counts Turbo navigations; adding
  any would double-count; it must stay in `<head>`; a future CSP must allow
  `www.googletagmanager.com` and `*.google-analytics.com`; the AdSense task's consent default goes
  before it. Then Google's snippet verbatim:

```html
<script async src="https://www.googletagmanager.com/gtag/js?id=G-NNXC2XRY9X"></script>
<script>
  window.dataLayer = window.dataLayer || [];
  function gtag(){dataLayer.push(arguments);}
  gtag('js', new Date());
  gtag('config', 'G-NNXC2XRY9X');
</script>
```

- [ ] **Step 4: Render it** in `app/views/layouts/books/application.html.erb`, on its own line
  directly after the `tg-page-request` meta line (line 4) and before `<title>`:
  `<%= render "layouts/books/google_analytics" if Rails.env.production? %>`

- [ ] **Step 5: Run the tests; both pass**

Run: `bin/rails test test/controllers/books/layout_test.rb`
Expected: all tests PASS.

- [ ] **Step 6: Add the owner's steps to `docs/launch-todo.md`**, in that file's existing voice
  (bold lead, who runs it, when it is safe):
  - **§4, new step 35** (after step 34): "Google Analytics: turn on Enhanced measurement. Shane, in
    the GA UI. Safe now." Path: Admin → Data streams → "The Greatest Books" (`G-NNXC2XRY9X`) →
    Enhanced measurement on; in its gear menu keep "Page changes based on browser history events"
    ticked, keep page views, scrolls, outbound clicks, site search and file downloads, turn form
    interactions off (noisy, fires on sign-in forms). Why it matters: the new site navigates with
    Turbo, so without it GA counts only the landing page of each visit. Safe for the legacy site,
    which does full reloads.
  - **§5.2, new bullet** (after the Sitemap bullet): "Google Analytics: check Realtime." Once
    thegreatestbooks.org serves this app, open GA Realtime, click through several books pages, and
    confirm each page change shows exactly one `page_view`. Zero after the first page means step 35
    was not done; two per page means page-view code was added on top of Enhanced measurement.

- [ ] **Step 7: Full verification**

Run: `bin/rails test` then `bundle exec standardrb`
Expected: 0 failures, 0 errors, no new warning lines; standardrb reports no offenses.

- [ ] **Step 8: Commit**

```bash
git add web-app/app/views/layouts/books/_google_analytics.html.erb \
        web-app/app/views/layouts/books/application.html.erb \
        web-app/test/controllers/books/layout_test.rb docs/launch-todo.md
git commit -m "Books: load the GA4 tag (G-NNXC2XRY9X) in production"
```

No E2E test: this adds no page or flow, and E2E runs against development, where the tag is off.
