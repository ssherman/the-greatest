# Books: Google Analytics (GA4)

## Intent

Books launches soon on the domain the legacy site serves today, and the new books layout carries no
Google tag at all. Visitor analytics must keep working across the switch-over, and the history the
legacy site has built up must carry on in the same place. AdSense is a separate, later task.

## Current state

- **Legacy site** (`the-greatest-books/admin/app/views/layouts/application.html.erb`) loads a Google
  Tag Manager container, `GTM-KM9HBDJP` (head snippet plus a noscript iframe), and a Universal
  Analytics snippet, `UA-11479131-1`. Universal Analytics stopped processing data in July 2024, so
  that snippet is dead.
- The GTM container feeds the GA4 property whose web stream is **"The Greatest Books", Measurement ID
  `G-NNXC2XRY9X`**. The stream reported data collection active in the past 48 hours on 2026-12-10.
  The new app does not feed it: `G-NNXC2XRY9X` appears only as the `measurementId` in the Firebase
  config (`app/javascript/services/firebase_auth_service.js`), and the app never initialises Firebase
  Analytics.
- That stream's **Enhanced measurement is off**, so it records only the `page_view` sent when the tag
  loads. That suffices for the legacy site, which forces a full reload on every navigation
  (`turbo-visit-control: reload`).
- The new books site navigates with **Turbo Drive** (`history.pushState`, no reload). With Enhanced
  measurement off, a visit would record its landing page and nothing after it.
- Music already has a plain gtag.js snippet (`G-ZMR7L9F20R`) in `layouts/music/application.html.erb`,
  rendered in every environment.
- No Content Security Policy is active (`config/initializers/content_security_policy.rb` is all
  comments). The books privacy page already discloses cookies and third-party analytics.

## Goals

- Every production books page sends GA4 data to `G-NNXC2XRY9X`.
- Turbo Drive navigations count as page views, each exactly once.
- Development and test traffic never reaches GA.

## Non-goals

- Cookie consent / Consent Mode v2. This belongs to the AdSense task, which needs a Google-certified
  CMP for EEA/UK traffic anyway. This design only leaves room for it (see below).
- AdSense.
- Sending a signed-in `user_id` or any custom events to GA.
- Changing music's snippet (including its non-production firing).
- Search Console verification.

## Anti-goals

- Double-counted page views: a manual `turbo:load` page_view **and** GA4's history-change detection
  both firing.
- Dev/test sessions polluting the production property.

## Approaches

1. **Plain gtag.js snippet sending to `G-NNXC2XRY9X`. CHOSEN.** This matches music, keeps the
   property's history unbroken, and adds no second dashboard. Google's current guidance is to use
   gtag.js directly when GA is the only Google tag on the site.
2. **Reuse the GTM container `GTM-KM9HBDJP`.** Works, but adds a Tag Manager UI the owner does not
   use and hides what fires behind it. Rejected.
3. **New GA4 property.** Throws away history for no benefit. Rejected.

The owner chose approach 1 on 2026-12-10.

## Design

- A books-only partial renders the standard gtag.js snippet for `G-NNXC2XRY9X` inside `<head>` of
  `layouts/books/application.html.erb`, early in the head. Inside `<head>`, Turbo's head merge
  keeps it loaded once across visits. Inline `<script>`s in `<body>` would re-run on every Turbo
  visit.
- It renders **only in production** (`Rails.env.production?`).
- **No page-view JavaScript of our own.** GA4 Enhanced measurement's "page changes based on browser
  history events" picks up Turbo Drive's `pushState`/`popstate` navigations. This is Google's
  documented approach for History-API sites, and it is the single source of page views.
- The snippet is placed so the AdSense task can put a `gtag('consent', 'default', …)` call
  **before** the `config` call. Google requires the default consent state to be set before any tag
  sends data.
- The Tag Manager container and the Universal Analytics snippet stay behind with the legacy site.

## Owner's manual steps (go in the books launch todo doc)

1. In GA: Admin → Data streams → "The Greatest Books" → turn **Enhanced measurement on**. In its
   gear menu, keep **"Page changes based on browser history events"** ticked. Page views, scrolls,
   outbound clicks, site search (default params include `q`, which books search uses) and file
   downloads stay on. Turn **form interactions off**: it is noisy and fires on the sign-in forms.
   This is safe to do before launch: the legacy site does full reloads and only gains extra event
   types.
2. After the launch deploy: open GA Realtime (or DebugView via Tag Assistant), click through a few
   pages on the books site, and confirm each page change records exactly one `page_view`.

## Left to the builder

- Partial name/location and whether the ID is a literal in the partial or a constant. It is public,
  and music hardcodes its ID.
- Test coverage: something that proves the snippet renders in production and not in other
  environments, without asserting on markup a designer could change. No E2E test: this adds no
  user-facing page or flow, and E2E runs against development, where the tag is off.
- Adding the manual steps above to the books launch todo doc.
