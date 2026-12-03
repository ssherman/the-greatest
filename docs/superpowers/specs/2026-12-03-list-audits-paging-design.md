# List audits page: paging — design

Small change. Books admin → List Audits (`/admin/list_audits`).

## Why

The page lists only the 50 most recently started audits (`RECENT = 50` in
`Admin::Books::ListAuditsController`). Shane wants to go through every audit, not just the latest
batch. Paging is enough for now.

## Goals, non-goals

- **Goal:** every Books list audit is reachable from the page, 50 at a time, newest first.
- **Non-goals (Shane, for now):** filters, search, sorting controls.
- **Unchanged:** the four counts at the top, the Copy prompt button, the table's columns, the
  Release action.

## Approaches

1. **Numbered pages with pagy, as the other admin lists do (picked).** Donations, Memberships,
   Stripe Events and Goodreads Imports already page at 50 per page with `@pagy.series_nav`. Same
   look and behaviour as those, and each page has its own URL (`?page=N`) to come back to.
2. **"Load more" / endless scrolling.** No admin page does this, and it loses your place.
3. **Remove the cap and show everything.** Fine at today's size, but the page grows with every
   finished audit.

## Design

- **Controller:** replace the `RECENT` limit with
  `@pagy, @audits = pagy(scope, limit: PER_PAGE)` where `PER_PAGE = 50`.
- **Order:** `started_at: :desc, id: :desc`. The `id` tiebreak is required: audits can share a
  `started_at`, and without a total order rows can repeat or vanish across page boundaries.
- **Heading:** "Most recent audits" becomes "Audits", with the total (`@pagy.count`) beside it.
- **Page links:** `@pagy.series_nav` under the table, centred, only when `@pagy.pages > 1`. Same
  markup as `app/views/admin/books/goodreads_imports/index.html.erb`. The page is not inside a Turbo
  Frame, so the links need no frame handling.
- **Release:** already `redirect_back_or_to`, so releasing an audit on page 3 returns to page 3. No
  change.

## Builder's calls (made by Claude, not decided by Shane)

- **Out-of-range pages:** pagy 43.8.8 does not raise by default (`raise_range_error` is off), so
  `?page=999` renders an empty table. The empty state "No audits yet." should show only when there
  are no audits at all (`@pagy.count.zero?`). On a page past the end, show a short "No audits on
  this page" line, or leave the table empty. Either is fine.
- **Tests:**
  - Controller test (`test/controllers/admin/books/list_audits_controller_test.rb`): with more than
    50 Books audits, page 1 and page 2 both return 200, and page 2 holds the remainder. Also cover
    an out-of-range page returning 200. Create the extra audits in the test, not as fixtures.
  - E2E (`e2e/tests/books/admin/list-audits.spec.ts`, which stays read-only): the page shows audit
    rows; when a page nav is present, following page 2 loads rows. The development database holds 48
    audits today, so there is only one page there until a refresh brings production's audits in.
    Do not seed 50+ audits through `e2e:prepare`. They would land in the shared development database
    and skew the real counts at the top of the page.
