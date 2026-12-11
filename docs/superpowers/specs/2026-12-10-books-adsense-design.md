# Google AdSense on the books site — design

**Date:** 2026-12-10 · **Scope:** books domain only (thegreatestbooks.org, `new.` until cutover)

## Intent

The legacy books site earns from Google AdSense, and the new app must carry that revenue across
the cutover. The legacy site got ugly: up to ten ads in a 50-book list, Multiplex blocks in every
sidebar, and Auto ads layered on top. This time we want fewer ads, placed where they earn, and
nothing that would annoy a reader enough to leave. Paying members never see an ad. Shane wants to
keep the new site's instant (Turbo Drive) navigation for everyone, including the non-members who
are most of the traffic.

## What the data says (AdSense, legacy site, ~1 month, captured 2026-12-10)

Revenue fell from $1,000+ a month to about $300–500 a month. In the sample period:

| Format | Placement | Earnings | Share | Impressions | Impression RPM |
|---|---|---|---|---|---|
| Anchor | Auto ads | $133.80 | 45% | 128,959 | $1.04 |
| Vignette | Auto ads | $88.99 | 30% | 28,215 | $3.15 |
| In-feed (every 5th book) | Manual | $33.51 | 11% | 153,658 | $0.22 |
| Ad intents (chip/link/anchor) | Auto ads | $27.38 | 9% | 4,170 | ~$6.40 |
| Display | Auto ads | $7.00 | 2% | 17,763 | $0.39 |
| Multiplex (sidebar) | Manual | $6.67 | 2% | 46,038 | $0.14 |
| Total | | $298.70 | | 379,094 | $0.79 |

By page, the homepage (the ranked grid) earned $105 (35%) at a $3.14 page RPM. A curated list page
(`/lists/475`) had the best page RPM, $7.17. Ranked pages 2–4 served 14–16 impressions per view
with no better page RPM than the homepage. The seven URLs AdSense reports add up to only about $120.
The rest is the long tail of book and author pages, so "high-value pages" means page *types*, not a
handful of URLs.

Conclusions:
- The clutter (in-feed and sidebar Multiplex) is 53% of impressions and 13% of revenue. Drop it.
- Anchor and vignette are 75% of revenue. Keep both, tamed.
- Ad intents have the highest RPM and no layout cost. Keep them.

## Goals

1. Carry AdSense revenue over to the new books site, close to the legacy level.
2. Ads appear only on public browsing pages, never on pages where someone is getting a task done.
3. Members never see an ad, never load AdSense code, and never see an ad flash before it hides.
4. Turbo Drive's instant navigation stays for everyone, interrupted only by a periodic real page
   load for non-members (see Approaches).
5. A proper consent setup: Google's certified CMP for EEA/UK/CH and US states, with GA4 consent mode.

## Non-goals

- Music, games and movies. Nothing here applies to their layouts.
- Google Ad Manager / GPT. It is the only Google stack with documented SPA support, but only for
  interstitials (not anchors), sign-up may need a sales call, and it is days of setup. Revisit only
  if the hybrid below loses too much.
- Offerwall, AdSense for Search and side rails. Possible later experiments, not part of this work.
- Turning ads on for music or games.

## Anti-goals (a failure even if it technically works)

- A member sees an ad, even briefly.
- An ad on a utility page: My lists, profile, reading goals, Goodreads import, settings, sign-in,
  membership, checkout, list submission, contact.
- Ad density like the legacy site's: more than two in-page ad rows on a page.
- Layout jumps as ads load (CLS), or blank boxes where no ad filled.
- Anything AdSense policy forbids: refreshing ads without a user action, moving or restyling Google's
  injected ad elements, hiding a loaded unit with `display:none`.

## Constraints found in the codebase

- **Pages are edge-cached and identical for every visitor** (`Cacheable`, up to 24h at Cloudflare).
  The server cannot render ads or omit them per user. The member/non-member decision happens in the
  browser, the same way the Members nav link is revealed (`membership_state_controller.js`).
- **Membership is known client-side** from the `tg_uid` cookie (signed in or not) and the cached
  per-user state in localStorage (`tg:user_list_state:books`, `state.membership.member`), kept fresh
  by `user_list_state_controller.js`. It dispatches `user-list-state:loaded`, `:updated` and
  `:cleared` on `window`. Never add a page-load fetch for per-user state
  ([[cached-user-state]]): read the cache and the events.
- **Turbo Drive replaces `<body>` on every visit.** AdSense Auto ads do not re-run after a
  soft navigation. The anchor is removed with the old body. There is no API to tell AdSense that a
  new page loaded, and Google has told publishers AdSense is not built for SPAs. Manual units do work:
  render a fresh `<ins class="adsbygoogle">` and push it once.
- **Vignettes and Turbo both want the link click.** Google's vignette trigger intercepts a click on a
  same-site `<a>`. Turbo's link observer ignores clicks already `defaultPrevented`, so a click the
  vignette takes becomes a full browser navigation after the ad closes. Verify this in a real browser
  (see Open questions).
- **The ranked grid is `Books::CardComponent::GRID_CONTAINER_CLASS`**: 2, 3, 4, 5 and 6 columns at
  base/sm/md/lg/xl, 100 books a page. The homepage is `books/ranked_items#index`. Lists, authors,
  global canon and archives reuse the same grid class.
- **No CSP is enforced** (`content_security_policy.rb` is entirely commented out). If one is enabled
  later, it must allow the AdSense and Funding Choices hosts.
- **GA4 is already in production** (`layouts/books/_google_analytics.html.erb`, PR #602) with no
  consent defaults. [[books-google-analytics]] records what this task must add.

## Approaches considered

**A. Full page loads for non-members.** Load Auto ads and turn Turbo Drive off for non-members, so
every click is a real navigation, as on the legacy site. Keeps all anchor and vignette revenue.
*Rejected:* Shane does not want to lose instant navigation for most of his visitors.

**B. Turbo everywhere, manual units only.** *Rejected:* gives up the anchor and the vignette, 75% of
revenue. Trying to keep the anchor alive across body swaps (moving Google's injected iframe or
marking it `data-turbo-permanent`) reloads the iframe and risks the "altering ad code" policy.
Nobody reports it working.

**C. Turbo Drive off for everyone.** *Rejected:* no simpler than A, and members lose instant
navigation for no benefit.

**D. Timed hybrid (chosen).** Members always get Turbo and never load AdSense. Non-members get Turbo
too, until a configurable time has passed since their last real page load. Their next link click is
then a real navigation: Auto ads run again, the anchor comes back, and the vignette can catch that
click. In-page ad rows are manual units, so they earn on every page view, soft or hard, and offset
the anchor impressions lost between real loads. Shane picked this on 2026-12-10.

**Honest cost of D.** The anchor shows once per real load instead of once per page view. How much
anchor revenue that loses depends on pages per session, and nobody has published figures. The gap
is therefore a setting, not a constant: `0` reproduces the legacy behaviour (every click a real
load), and a very large value means pure Turbo.

## Design

### 1. Which pages carry ads

Ads are opt-in per page. Each eligible view marks itself (for example a `content_for` that the
layout renders as `<meta name="tg-ads" content="1">` in `<head>`). The marker is the same for every
visitor, so it is safe in cached HTML. A page with no marker never loads AdSense.

Eligible: the ranked grid (homepage and its pages), category and filtered ranking pages, the
`/categories` and `/countries` browse indexes (and the legacy `/genres` route), curated list pages
and the lists index, book pages, author pages and the authors index, global canon, ranking archives,
similar books, the rankings methodology page, search results, public saved searches
(`/searches/:id`), and the news index and news posts.

Never eligible: everything under `/my/`, profiles, reading goals, Goodreads import, list submission,
contact, sign-in, admin, error pages and the public API. Also never: `/recommendations` (personal to
the reader), other people's public reading lists (`/user_lists/:id`, user-written content that would
put the AdSense account at risk), `/developers`, the privacy policy and deletion policy. **Never on
any membership page** (Shane, 2026-12-10): `/membership`, `/membership/thanks`, the members' area
`/members`, and any checkout, donation or billing-portal page. Selling a membership next to an ad is
exactly what this must not do.

Grid ad rows (section 4) go on every eligible page that renders `GRID_CONTAINER_CLASS`, public saved
searches included.

### 2. Who sees ads (client-side, before AdSense loads)

One small module runs on every page load and every Turbo visit:

- Page not eligible: do nothing.
- No `tg_uid` cookie (signed out): not a member, so ads.
- `tg_uid` present and the cached state for that user says `membership.member === true`: no ads.
- `tg_uid` present, state cached and not a member: ads.
- `tg_uid` present but no cached state yet (the first page after sign-in): wait for
  `user-list-state:loaded`/`:updated`. If no answer comes, **no ads on that page**. A member seeing
  an ad is worse than a non-member missing one page of ads.
- `user-list-state:cleared` or `auth:signout`: re-evaluate.
- Cached state that is out of date (the `tg_state_mark` cookie has moved, as it does right after
  checkout, or the entry is older than the re-check window): wait for the re-check before loading
  ads, by the same tie-break. On pages that skip the re-check, that means no ads for that view.

AdSense (`adsbygoogle.js?client=ca-pub-2193700692946691`) is loaded **at most once per document**,
only after this check passes. Members therefore never download Google ad code. The legacy
`TgbHideAds` cookie is not carried over.

### 3. The timed real-load rule (non-members only)

- Record the time of each real page load in `sessionStorage` (only when AdSense was loaded on it).
- On `turbo:click`, if the visitor is a non-member and at least *T* has passed since the last real
  load, cancel the event. Turbo's documented behaviour is that the click then falls through to the
  browser as a normal navigation. The vignette can take this click.
- *T* comes from Rails config (an ENV-backed `config.x` value, rendered into the page as a meta tag
  or data attribute), default **3 minutes**. `0` means every click is a real load. Tune it in Rails
  config, not an admin UI ([[tune-via-rails-config-not-admin-ui]]).
- Members are never affected.
- Moving between an eligible and an ineligible page must not leave ad code where it does not belong.
  A soft visit from a page that loaded AdSense to an ineligible page must not show an ad. The
  builder picks the mechanism, for example forcing that one visit to be a real load. A soft visit
  from an ineligible page to an eligible one may load AdSense then.

### 4. In-page ad rows in the grid

A manual **display** unit (responsive, horizontal) rendered as a full-width grid item
(`col-span-full`) inside `GRID_CONTAINER_CLASS` grids, on eligible grid pages only.

- **At most two ad rows per page.** Never on the first screen.
- **Only at row boundaries at every breakpoint.** The column counts are 2, 3, 4, 5 and 6, so a
  position must be a multiple of 60 to land cleanly at every width. After book 60 is the first slot.
  The builder finds a second clean placement (for example by changing which slot renders per
  breakpoint), or ships one row per page if none is clean.
- **Reserve the space** with a CSS `min-height` so the covers do not jump.
- **Hide unfilled slots**: `ins.adsbygoogle[data-ad-status="unfilled"] { display: none !important }`.
  The wrapper must collapse with it, including any reserved height.
- **Turbo-safe filling**: a Stimulus controller on the slot pushes `adsbygoogle` once in `connect()`,
  only when the visitor-check in section 2 allows ads, and only if the `<ins>` has no
  `data-adsbygoogle-status` yet. The slot is excluded from Turbo's snapshot cache (or reset on
  `turbo:before-cache`), so a back-button restore renders an empty slot rather than a filled one
  that would raise "All 'ins' elements already have ads".
- No timers, no re-pushing a filled slot. A new unit is pushed only on a user-initiated navigation.

Book pages get no in-page unit in this work: the anchor, the vignette and ad intents cover them.

### 5. AdSense dashboard settings (manual; Shane, in AdSense, site `thegreatestbooks.org`)

These are per-site and **also change the legacy site immediately**, which is wanted.

- Auto ads **on**: anchor and vignette on; in-page (banner and Multiplex) **off**, because our own
  rows replace them; side rails off; ad intents on.
- Anchor: bottom only, dynamic (collapsible) anchors on.
- Vignette: frequency set to match *T* (3 minutes to start). "Allow additional triggers" **off**,
  meaning navigation clicks only, not taps, tab switches or inactivity.
- Create one new manual Display unit for the grid rows and give its slot id to the builder.
- Delete or retire the legacy in-feed and multiplex-sidebar units after cutover.

### 6. Consent

- **AdSense Privacy & messaging** (manual): publish the European regulations message (EEA, UK, CH)
  and the US state regulations message. Turn on the two consent-mode settings (advertising, then
  analytics storage) so the Google CMP updates GA4's consent too.
- **GA4 partial**: add `gtag('consent', 'default', {...})` before `gtag('config', ...)`, with
  `ad_storage`, `ad_user_data`, `ad_personalization` and `analytics_storage` set to `denied` for the
  EEA, UK and CH `region` list, and `wait_for_update` so the CMP can answer. Everywhere else
  defaults to granted. Add `data-turbo-track="reload"` to the inline script ([[books-google-analytics]]).
- **Accepted trade-off:** the Google CMP ships with the AdSense script, and members never load it.
  European members therefore stay at denied for GA4: cookieless pings only, with no banner shown.
  Their analytics are modelled rather than counted.
- **Same trade-off for non-members on pages without ads** (designer's call): they never load the CMP
  there either, so GA4 stays at the denied default on those views in Europe, even after they
  accepted on an ad page. No separate CMP-only loader is built.

### 7. ads.txt

Serve `google.com, pub-2193700692946691, DIRECT, f08c47fec0942fa0` at `/ads.txt` on the **books
host only**, through a books-constrained route rather than `public/`, which every domain serves. It
must be live before DNS moves at cutover, because Google reads `ads.txt` from the root domain and
legacy stops serving it then.

### 8. Rollout and measurement

- Production only, like GA (no ad code in development or test), behind a kill switch (an ENV-backed
  config flag) so ads can be turned off without a deploy revert. The flag and *T* reach the browser
  through edge-cached HTML, so turning ads off means changing the ENV value, redeploying, and pressing
  the admin "Purge Cache" button (or waiting up to 24 hours). That is fast enough (designer's call);
  no uncached flag source is built.
- The grid unit's slot id is an ENV value until Shane creates the unit.
- While books runs on `new.thegreatestbooks.org`, ads may serve there too, because the subdomain is
  under the approved site. Keep the flag off until launch unless Shane wants an early read.
- After launch, compare AdSense earnings, impressions per page view, and anchor and vignette
  impressions against the legacy baseline above. Adjust *T* after about two weeks.
- Add every manual step (sections 5–7 and the *T* review) to `docs/launch-todo.md` in the same PR.

## Left to the builder

- Module layout (a Stimulus controller on `<body>` vs a plain module imported by the books entry
  point), and exactly how it reads `user_list_state`.
- The second clean grid placement, or the decision to ship one row.
- The mechanism for soft visits between eligible and ineligible pages.
- Reserved height values per breakpoint.

## Open questions to verify in a real browser before relying on them

- Does the vignette fire on the forced real-load click, with Turbo running, and land on the right
  URL afterwards?
- Does a vignette's own click interception cause a real navigation on clicks *before* *T* has
  elapsed? If so, that is harmless (it is a real load), but it changes the effective cadence.
- Does the anchor reappear on every real load when the anchor frequency settings are on?

## Testing

- Unit-test the decision logic (eligible × signed-in × member × state-known) and the *T* gate as
  pure functions where possible.
- Integration tests: eligible pages render the marker, ineligible pages do not; the ads.txt route
  answers on the books host and 404s on music and games.
- Playwright E2E (production code paths are off in test, so stub the loader): a signed-out visitor
  on an eligible page gets an ad slot that requests AdSense; a member gets none; `/my/` pages never
  do; the *T* gate turns a click into a full navigation.
