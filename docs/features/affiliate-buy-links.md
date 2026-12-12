# Affiliate buy links

Every book page shows a "Buy this book" box with up to two affiliate links, Bookshop.org first and
Amazon second, and every book card shows a one-line version ("Buy: Bookshop · Amazon"). The links go
straight to the store: no prices are shown and nothing is tracked. Each link opens in a new tab with
`rel="sponsored noopener"`. The box says "We may earn a commission."; the full disclosure, which
includes "As an Amazon Associate we earn from qualifying purchases.", is
`FooterComponent::AFFILIATE_DISCLOSURE`, shown in the footer of every books-domain page. Design: `docs/superpowers/specs/2026-11-28-affiliate-buy-links-design.md`.
This is books only; music and games keep their import-time Amazon enrichment untouched.

## The `buy_links` table

One row per (purchasable, store), unique on `purchasable_type, purchasable_id, store`. Today the
purchasable is always a `Books::Book`; the columns are polymorphic so another domain can use it.

| Column | Meaning |
|---|---|
| `store` | enum `amazon: 0`, `bookshop_org: 1` |
| `code` | what the store's URL is built from: an ASIN (Amazon) or an ISBN-13 (Bookshop.org) |
| `legacy_code` | the ISBN-13 imported from the legacy site's Bookshop.org URL, kept apart from `code` |
| `pinned_code` | an admin's override. A pinned row is always shown and no job rewrites it |
| `hidden` | an admin's switch. A hidden row is never shown and no job rewrites it |
| `status` | enum `unchecked`, `available`, `unavailable` |
| `checked_at` | when the row was last decided. `nil` means due |
| `variantable` | the edition the code belongs to (polymorphic) |

`BuyLink#effective_code` is the pin, else `code`. `BuyLink#displayable?` decides what shows:

- a hidden row, or one with no effective code, never shows;
- a pinned row always shows;
- an Amazon row shows when `available`;
- a Bookshop.org row shows when `available`, or when `unchecked` and its `code` is still the
  `legacy_code`. That is what lets the imported legacy links render before any stock check has run.

`BuyLink.for_display` filters to displayable rows and puts Bookshop.org first. URLs come from the
store classes (below): Amazon
`https://www.amazon.com/dp/<ASIN>?tag=<AMAZON_PRODUCT_API_PARTNER_KEY>&linkCode=osi&th=1&psc=1`, exactly
the shape of the Creators API's own `detailPageURL`. Keep those parameters: Amazon credits a sale to
the Creators API through `linkCode=osi`, and that credit sets the account's daily call allowance and
keeps API access. Bookshop.org `https://bookshop.org/a/<affiliate id>/<ISBN-13>`. The Bookshop.org affiliate id is
`config.x.buy_links.bookshop_affiliate_id`.

## The edition rule

Both links point at the same edition, chosen by `Books::BuyEditionQuery`:

1. Candidates are the book's physical editions (hardcover, paperback, mass market: the list
   `Services::Books::AmazonProductService::PHYSICAL_BINDINGS`) that carry an ASIN.
2. English or unknown-language editions win over translations. A book that only has translations
   still gets one. English is matched by name as well as ISO code: production's `languages` rows
   have no ISO codes (English is the row named "English").
3. Among those: editions whose Amazon data was just refreshed first, then an edition with a `New`
   listing, then the best (lowest) Amazon sales rank, then the lowest id.

When an edition holds several ASINs, `BuyEditionQuery.asin_for` takes the one in the edition's last
written `metadata["amazon"]`, else the lowest identifier id.

`Services::Books::BuyLinks::Sync` applies the rule. It is called at the end of every successful
`Services::Books::AmazonProductService` run (including the "no products found" returns) and by the
backfill. It sets the Amazon row to the picked edition's ASIN and `available`, or clears the code and
marks it `unavailable` when no edition qualifies. When the Amazon code changed (or the Bookshop.org
row is new) it sets the Bookshop.org row's `checked_at` to `nil` so the scheduled check looks again.
It never clears a Bookshop.org `code` or `legacy_code`, and never touches a pinned or hidden row.

**Merging books.** `Books::Book::Merger` keeps one row per store on the target: stores the target
lacks move over, the source's other rows are dropped (counted in `stats[:buy_links_dropped]`). Before
that, a source Bookshop.org `legacy_code` is copied onto the target's Bookshop.org row when that row
has none; when the row is also codeless, `unchecked`, unpinned and unhidden it takes the legacy code as
`code` too, with `checked_at` nil. After the merge commits, `Sync` runs for the target so the moved
editions are considered. A failure there is logged, never raised.

## How Bookshop.org stock is decided

`Services::Books::BuyLinks::BookshopCheck` asks the page fetcher (`docs/features/page-fetcher-service.md`)
for `https://bookshop.org/a/<affiliate id>/<ISBN-13>` with `wait_until: "load"`. A candidate's answer is:

- **200 whose final URL path starts with `/p/`**: stocked. The row takes that ISBN-13 as `code`, the
  candidate's edition as `variantable`, status `available`.
- **404**: not stocked. The next candidate is tried.
- **Anything else** (a 403, a 5xx, a 200 that ends on another page such as the home page): says
  nothing about stock. The service raises `BookshopCheck::Inconclusive` and writes nothing, so the job
  retries. Fetcher errors propagate the same way.

Candidates are ISBN-13 only, de-duplicated, in this order: the Amazon row's buy edition, the row's
`legacy_code`, then the book's other physical editions, English or unknown-language first, then by popularity, then id. The first one stocked
wins. If none is, the row is `unavailable` with no code. Either way `checked_at` is stamped. A pinned
or hidden row is skipped without a request.

## The two schedulers

Both run from `config/schedule.yml` every minute, do nothing unless their switch is on, and only top
up a queue once it has drained below `scheduler_low_water` (10), adding `scheduler_batch_size` (50)
books. Ranked books (in the default primary books ranking configuration) come first, best rank first;
unranked books only fill what ranked ones leave of the batch; the Amazon refresh takes them most-listed first (`books_books.user_list_users_count`, the number of distinct readers with the book on a list, refreshed daily by `Books::UserListCountsJob`, then by id), the Bookshop.org check by row id.

| | Amazon refresh | Bookshop.org check |
|---|---|---|
| Scheduler | `Books::AmazonRefreshSchedulerJob` | `Books::BookshopCheckSchedulerJob` |
| Switch | `BOOKS_AMAZON_REFRESH_ENABLED` (`1` or `true`) | `BOOKS_BOOKSHOP_CHECKS_ENABLED` (`1` or `true`) |
| Due query | `Books::AmazonRefreshDueQuery` | `Books::BookshopCheckDueQuery` |
| Worker job | `Books::AmazonRefreshJob` | `Books::BookshopCheckJob` |
| Queue and capsule | `amazon_refresh`, concurrency 1 | `bookshop_check`, concurrency 1 |
| Due when | `amazon_enriched_at` is nil, older than 90 days, or older than the first-pass cutoff | row unpinned and unhidden, `checked_at` nil or older than 90 days |

- **First-pass cutoff.** `BOOKS_AMAZON_FIRST_PASS_CUTOFF` (ISO 8601, for example
  `2026-12-01T00:00:00Z`) makes every book enriched before that instant due, so the first pass also
  covers books enriched in October and November. Set it to the deploy time. Unset, only the 90-day rule
  applies. A malformed value is logged as an error and ignored.
- **Amazon pacing.** The refresh job takes its slots from its own limiter (`amazon:refresh`,
  `refresh_books_per_minute`, 10 a minute: a book makes up to 3 searches, so a higher rate could take
  the whole 1 rps budget and starve live imports), and each call goes through
  `Services::Amazon::RateLimit` (below). A job whose book was refreshed within the last day returns
  without a call. Books created in the last day are not due: the import workflow enriches them.
- **Failures and throttling.** Only a book that cannot be searched at all
  (`AmazonProductService::PERMANENT_ERRORS`: no title, no authors) is stamped at once. Every other
  failure (Amazon, the AI call, the buy-link sync, an unexpected error) is not stamped: the job raises,
  Sidekiq retries (3), and the one-day guard does not skip the retry. When the retries run out,
  `sidekiq_retries_exhausted` stamps `amazon_enriched_at`, so a failure that never clears goes to the
  back of the 90-day cycle instead of leading every ranked batch. A 429 ("responded 429") writes a 10-minute pause
  (`Books::AmazonRefreshPause`, cache key `buy_links:amazon_refresh:paused_until`): the scheduler
  enqueues nothing and a running job re-schedules itself until it is over. A locked book is not
  stamped and stays due.
- **Bookshop.org pacing.** One check at a time (one capsule thread), so it holds at most one of the
  page fetcher's browsers. A job returns without a request when the row was checked within the last
  day. After the 5 retries are used up, `checked_at` is stamped (status untouched) so the scheduler
  moves on.

Tunables are Rails config in `config/initializers/buy_links.rb`, not an admin screen:
`config.x.buy_links.{bookshop_affiliate_id, books_refresh_enabled, bookshop_checks_enabled,
refresh_interval, bookshop_recheck_interval, scheduler_low_water, scheduler_batch_size,
refresh_books_per_minute, card_line_enabled, first_pass_cutoff}`. `card_line_enabled` turns off the
card line only; the book page box is unaffected.

## The shared Amazon limit

All Creators API calls (books, music, games, the refresher) share one Associates quota, so every call
passes through `Services::Amazon::RateLimit.acquire!`, a `DistributedRateLimiter` on the key
`amazon:creators_api`. The rate is `AMAZON_REQUESTS_PER_SECOND` (default 1; stored as
`config.x.amazon.requests_per_second`). It is `nil` in test, which disables the limiter so tests never
reach Redis. See `docs/features/amazon-creators-api.md`.

## The per-book lock

`Services::Books::AmazonProductService#call` takes a session-level Postgres advisory lock keyed
`(LOCK_NAMESPACE, book id)` for the whole run, so two enrichments of one book never pick a buy edition
from a half-written set. A run that finds the book locked does nothing and returns
`{success: false, locked: true}`. The refresher leaves a locked book unstamped so it stays due. The
lock is released in an `ensure`, and Postgres frees it if the worker dies.

## Day-one fill and the legacy import

- **Backfill.** `bin/rails books:buy_links:backfill` queues `Books::BuyLinksBackfillJob` from id 0 on
  `low`. It runs `Sync` for 500 books at a time and re-enqueues itself after the last id, over every
  book that has editions. Local data only, no Amazon calls, safe to re-run.
- **Legacy import.** The legacy site stored a Bookshop.org URL per book, ending in the EAN.
  `bin/rails "books:buy_links:import_legacy_bookshop[dry_run]"` runs
  `Services::Books::BuyLinks::LegacyBookshopImport` inline and prints the counts (`imported`,
  `skipped_missing_book`, `skipped_bad_url`, `unchanged`), writing nothing. `[apply]` enqueues
  `Books::LegacyBookshopImportJob` on `low` (about 77,000 rows) and the counts go to the worker log
  ("Legacy Bookshop.org import applied: ..."). The import always stores the ISBN-13 in `legacy_code`.
  It fills `code` (status `unchecked`) only on a row that is `unchecked`, codeless, unpinned and
  unhidden, so it never resurrects an `unavailable` row, a hidden one or a pinned one. A changed
  `legacy_code` on an unpinned, unhidden `unavailable` row sets `checked_at` to nil so the check tries
  the new candidate (the row still does not render until a check finds it stocked). That makes it
  safe to re-run after each legacy sync. An argument other than `dry_run` or `apply` aborts with a
  usage line.

## Admin: pin and hide

On the admin book page (`app/views/admin/books/books/_buy_links.html.erb`,
`Admin::Books::BuyLinksController#update`) each store has a row with a pin field and a hide toggle.

- **Pin** an ASIN (Amazon) or an ISBN-13 or ISBN-10 (Bookshop.org). The code is normalized to the bare
  form (an Amazon ASIN is 10 upper-case letters or digits; a Bookshop.org code becomes an ISBN-13); an
  invalid code is refused with a message, and the model validates the same on save. A pin sets the row
  `available` and sets `variantable` to the book's edition that carries that code (or none), so a card
  never shows another edition beside the pin. A pinned row is exempt from every job.
- **Clear the pin** (empty field). The row's status resets to `unchecked`, so a codeless row never reads
  "Available". A cleared Bookshop.org row gets `checked_at` nil so the scheduler re-checks it in ranked
  order. A cleared Amazon row runs `Sync`, which re-picks its code and edition from the book's editions.
- **Amazon pin or clear aligns Bookshop.org.** Setting or clearing an Amazon pin sets the Bookshop.org
  row's `checked_at` to nil (it follows the Amazon edition), unless that row is pinned or hidden.
  Unhiding the Amazon row also runs `Sync`.
- **Hide** removes the link from every page without deleting the row; no job touches a hidden row.

## Rendering

`BuyLinks::BoxComponent` (book page) and `BuyLinks::CardLineComponent` (cards) both read
`purchasable.buy_links` through `BuyLinks::DisplayableLinks`, so every query that lists books must
`preload(:buy_links)`; in test a missing preload raises, outside test it logs. Pages are edge-cached,
so nothing in either component depends on the visitor. Book-level Amazon `ExternalLink` rows are no
longer created: the Amazon link on a book is its `buy_links` row.

## Adding a store

1. Add a class under `app/lib/buy_links/stores/` (in the `BuyLinks::Stores` module) with
   `display_name`, `normalize_code(raw)` (the bare code, or nil) and `url_for(code)`, and add it to
   `BuyLinks::Stores::REGISTRY`.
2. Add the value to the `store` enum in `BuyLink` (and to `DISPLAY_ORDER`).
3. Add a short name to `BuyLinks::CardLineComponent::SHORT_NAMES`, and the store's identifier type to
   `IDENTIFIER_TYPES` in the admin controller.
4. Decide how the store's `code` is filled (a job like the two above) and when `displayable?` should
   show an unchecked row.

## Launch

The steps to run in production are in `docs/launch-todo.md`, section 4, steps 25 to 28.
