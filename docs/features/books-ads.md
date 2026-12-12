# Books ads (Google AdSense)

Ads run on the books site only (thegreatestbooks.org, and `new.` until cutover). Music, games and
movies have none. The design and the legacy revenue numbers it was built from are in
`docs/superpowers/specs/2026-12-10-books-adsense-design.md`. This page describes what the code does
now and how to run it.

## What carries ads

- **Pages.** Ads are opt-in per controller: `ads_eligible` (`AdEligible` concern) marks a page, and the
  books layout then puts `data-tg-ads-page="1"` on `<body>`. Eligible pages are the public browsing
  pages: the ranked grid, categories, countries, curated lists, books, authors, global canon, ranking
  archives, search results, public saved searches and news. A search with no query (the bare search
  box) or no results carries no ads, because AdSense forbids ads on a screen without publisher content,
  and neither does a private saved search, even for its owner. Everything else never carries ads: `/my/`,
  profiles, sign-in, contact, list submission, admin, error pages, the API, and every membership,
  checkout and billing page. Selling a membership next to an ad is what this must not do.
- **A page must also return 2xx.** A 404 on an eligible route never gets the marker.
- **Three Google formats, all from Auto ads, set in the AdSense dashboard:** the bottom anchor, the
  vignette and ad intents. They need no code here beyond loading `adsbygoogle.js`.
- **One in-page row of our own.** `Books::AdRowComponent` renders a full-width horizontal display unit
  (`data-ad-format="horizontal"`, full-width-responsive off) after the 60th book card in a grid. 60 is
  the first position that sits on a row boundary at every grid width (2 to 6 columns). The row
  reserves 100px so covers do not jump, ships hidden, and is revealed only once `adsbygoogle.js` has
  loaded, so a visitor with an ad blocker sees nothing and no empty box. If AdSense reports the slot
  unfilled it collapses completely (`application.css`). It is `data-turbo-temporary`, so a Turbo
  snapshot or back navigation never restores a filled unit. It renders only when `BOOKS_ADS_GRID_SLOT`
  is set.

## Members never see ads

Pages are edge-cached and identical for every visitor, so the server cannot decide per user. The
`books--ads` Stimulus controller decides in the browser, before any Google code loads:

- No `tg_uid` cookie (signed out): show ads.
- Signed in, cached user state says member: no ads, and `adsbygoogle.js` is never requested.
- Signed in, cached state says not a member: show ads.
- Signed in with no cached state yet, or an entry due for a re-check (older than an hour, or
  `tg_state_mark` has moved since): wait. A member seeing an ad is worse than a non-member missing one
  page.
- A failed re-check (network error, 429, 5xx, a Cloudflare challenge) leaves the entry due, so the
  visitor keeps waiting: no ads until a re-check succeeds. The staleness check is
  `needsRecheck()` on the user-list-state controller, which ignores that controller's five-minute
  back-off after a failure. Its `isStale()`, which honours the back-off, only decides whether a page
  load spends a request.

The decision re-runs on `user-list-state:loaded`, `:updated`, `:checked`, `:cleared` and
`auth:signout`. `:checked` fires when a stale-state re-check completes, including a 304, so a signed-in
non-member whose cache was stale gets ads as soon as the re-check confirms. This controller never
fetches user state itself; it reads what `user_list_state_controller.js` already keeps. The pure rules
are in `controllers/books/ads/policy.js`; per-document state is in `ads/runtime.js`.

**If the decision changes after AdSense has loaded** (the visitor joins in another tab, or their entry
falls due for a re-check), the loaded code cannot be unloaded. From then on that document
fills no grid row, and the next visit of any kind (a click, a form, `Turbo.visit`, Back) is a real page
load, which gives a fresh document without ad code.

A join in another tab sends no event to this one: only the shared `tg_state_mark` cookie moves. So
`runtime.js` re-runs the decision at every `turbo:click` and `turbo:before-render` (the controller
registers it with `registerDecider`). The first click after the join sees the moved cookie, the entry
needs a re-check, the decision drops to "wait", and that click is a real load.

## Turbo and the timed real load

AdSense Auto ads place their units once per document and do not survive a Turbo body swap. So a
non-member's soft navigation keeps working, but every so often a click becomes a real page load:

- AdSense loads at most once per document. Each load stamps the time in `sessionStorage`.
- On `turbo:click`, if ads are loaded and at least *T* seconds have passed since that stamp, the click
  is cancelled and the browser does a normal navigation. Auto ads run again on the new document, the
  anchor returns, and the vignette can take that click.
- A soft visit from an ad page to a page without the marker is forced to a real load, so no page ever
  renders over loaded ad code (membership and account pages in particular).
- If `sessionStorage` is blocked every click is a real load.
- **No page of a document with ad code goes into Turbo's snapshot cache.** Google injects the anchor,
  the vignette and ad-intent links into `<body>`, outside our row, and a snapshot would clone them;
  Back or a preview would then put them back without Google's script. Once AdSense has loaded,
  `books--ads` calls `Turbo.cache.exemptPageFromCache()` on every page, so Back fetches the page again
  (still a soft visit). Members, who never load AdSense, keep the cache.

The grid row is a manual unit, so it fills on every page view, soft or real, while the visitor may
see ads.

### Tuning T

`BOOKS_ADS_REAL_LOAD_AFTER_SECONDS` sets *T*. Default 180. `0` makes every non-member click a real
load (the legacy behaviour); a very large value means pure Turbo. Shorter *T* earns more anchor and
vignette impressions and costs instant navigation. About two weeks after launch, compare AdSense
earnings, impressions per page view, and anchor and vignette impressions with the baseline table in
the spec, then adjust. The AdSense vignette frequency (3 minutes) should match *T*.

## Settings

| Variable | Meaning |
|---|---|
| `BOOKS_ADS_ENABLED` | `1` turns ads on in production. Anything else is off. |
| `BOOKS_ADS_GRID_SLOT` | Slot id of the grid Display unit made in AdSense. |
| `BOOKS_ADS_REAL_LOAD_AFTER_SECONDS` | *T*, default 180. Anything but a whole number of seconds, 0 or more, falls back to 180 (it never fails boot). |

Production values live in `sops secrets/.env.production`. They are read once at boot
(`config/initializers/books_ads.rb`) and rendered into the page as `meta[name=tg-ads-config]`
(`layouts/books/_ads_config.html.erb`), so changing one needs a deploy.

### Kill switch

Set `BOOKS_ADS_ENABLED` to anything but `1`, deploy, then press the admin "Purge Cache" button for the
books site. Cached pages carry the old setting for up to 24 hours otherwise. There is no uncached flag
source by design.

### Dev and E2E

Outside production, ads are on only when the cookie `tg_ads_dev=1` is set (Playwright sets it through
`e2e/helpers/ads.ts`). Production ignores the cookie. The grid slot defaults to a dummy id outside
production. Specs: `e2e/tests/books/ads.spec.ts` (signed out), `e2e/tests/books/account/ads.spec.ts`
(signed-in non-member) and `e2e/tests/books/member/ads.spec.ts` (member).

## Consent

- The GA4 partial (`layouts/books/_google_analytics.html.erb`) sets consent mode defaults before
  `config`: denied for the EEA, UK and Switzerland (with a 500 ms `wait_for_update`), granted elsewhere.
- Google's CMP arrives with `adsbygoogle.js`, configured in AdSense Privacy & messaging (a European
  regulations message and a US state regulations message, with both consent-mode settings on). It
  updates GA4's consent.
- Trade-off: members, and non-members on pages without ads, never load the CMP. In Europe their GA4
  stays at the denied default (cookieless pings, no banner), so those numbers are modelled.

## ads.txt

`Books::AdsTxtController` serves `google.com, pub-2193700692946691, DIRECT, f08c47fec0942fa0` at
`/ads.txt` through a route inside the books domain constraint, not `public/` (every domain serves
`public/`). Music and games 404 it. It must answer on thegreatestbooks.org before DNS moves, because
Google reads `ads.txt` from the root domain.

## Policy limits to keep

No refreshing ads without a user action, no moving or restyling Google's injected elements, no
`display:none` on a loaded unit (the unfilled-slot rule only hides slots Google reports as unfilled),
and at most the one grid row per page. If a Content Security Policy is ever enabled it must allow the
AdSense and Funding Choices hosts.

## Manual steps

The AdSense dashboard settings, the production variables, the cutover checks and the two-week review
are in `docs/launch-todo.md` (section 4 step 36, sections 5.2 and 5.3).
