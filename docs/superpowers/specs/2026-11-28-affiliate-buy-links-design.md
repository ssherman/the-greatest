# Affiliate buy links: design

Date: 2026-11-28. Status: draft for review.

## 1. Intent

The old books site shows "Purchase from Bookshop.org or Amazon" on every book. Affiliate commission
from those two links is one of the site's main sources of income. The new site has none of it: the
Amazon data is stored, but no public page renders a buy link, so launching books as it stands
switches that income off.

This design brings the buy links back for books, with a better choice of which edition each link
points at, and builds the parts that are not book-specific (stores, rendering, disclosure) so that
music and games, and stores beyond Amazon and Bookshop.org, can be added later without rework.

## 2. What exists today

**Old site** (`/home/shane/dev/the-greatest-books/admin`, read-only reference):

- Two plain links, no price: `app/views/books/show.html.erb:37-51` and the list-view row of
  `BookListItemComponent`. One URL per store, stored on the book (`primary_amazon_url`,
  `primary_bookshop_org_url`).
- Amazon: `Book#set_primary_amazon_url` takes the print edition with the lowest Amazon sales rank
  (the best seller). It is set once and never re-picked.
- Bookshop.org: an npm search CLI plus an AI match confirmation, saved as
  `https://bookshop.org/a/105133/<ean>`. 76,688 books have one. The scraper stopped returning
  results in July 2026, so nothing after that is trustworthy (see the project memory on legacy
  Bookshop data).
- The "sales" tables (`sellers`, `sales`) are offers (seller, edition, price). They fed only an
  orphaned editions page that nothing links to. Readers never saw prices.
- No disclosure text, no `rel="sponsored"`, no click tracking.

**New site** (dev database, a production copy, measured 2026-11-27/28):

- `ExternalLink` has 36,302 book-level Amazon links (the old site had 19,479), 124,321
  edition-level ones, 9,923 on 3,404 albums and 5,754 on 1,194 games. No public view renders any
  of them. `ExternalLink#trackable_url` calls a route that does not exist.
- Zero Bookshop.org links and zero `books_edition_bookshop_org_id` identifiers.
- `Books::Edition`: 229,052 editions on 58,421 books. 122,718 carry current Creators API data
  (`metadata` with `offersV2`) written October to November 2026; 105,232 are untouched since the
  July migration. `edition.popularity` holds the Amazon sales rank (lower is better).
- 42,317 books have `amazon_enriched_at`. Enrichment runs once per book: on import (the
  enrichment workflow's Amazon step) or through `books:amazon_enrich_ranked`. Nothing schedules a
  refresh (`config/schedule.yml` has no Amazon job).
- `Services::Books::AmazonProductService#attach_book_affiliate_link`
  (`web-app/app/lib/services/books/amazon_product_service.rb:121`) picks the physical edition with
  the lowest sales rank, and returns early if the book already has an Amazon link, so the first
  pick is permanent.
- Of the 36,302 book-level Amazon links, 5,330 point at a product with no New listing (used copies
  only). For about 1,218 of those another stored physical edition has a New listing; the other
  4,112 look out of print.
- 33,922 of the linked ASINs are ISBN-10 shaped; 2,380 are `B0…` ASINs with no ISBN in them.
- All Amazon jobs (books, music, games) run on the `serial` queue, a capsule with concurrency 1.
- `Books::Book#default_edition` was filled by the migration ordered `popularity DESC`
  (`web-app/app/lib/services/books_migration/edition_migrator.rb:57`), which marks the
  worst-selling edition. Only admin pages read it.

**Bookshop.org behaviour** (checked 2026-11-28 through the page fetcher):

- `https://bookshop.org/a/105133/9780385474542` (stocked) returns 200 after redirecting to
  `/p/books/things-fall-apart-chinua-achebe/d97b3dd8f3053540?ean=9780385474542&affiliate=105133`.
  The page is branded "The Greatest Books, Powered by Bookshop.org", lists formats and prices, and
  shows `EAN/UPC | 9780385474542`.
- `https://bookshop.org/a/105133/9780140000016` (not carried) returns 404.
- Bookshop.org has no public API or product feed. Links take an ISBN-13 only, not an ISBN-10.
- The Bookshop.org storefront is US-only; the UK and Spain stores are separate companies with
  separate affiliate accounts.

## 3. Goals, non-goals, anti-goals

**Goals**

1. Every book that Amazon or Bookshop.org sells shows a buy link to it on the book page and on
   book cards.
2. The link points at the edition a buyer most likely wants: a current, in-print hardcover or
   paperback, the best seller among them.
3. The Amazon and Bookshop.org links point at the same edition whenever Bookshop.org carries it.
4. The data stays current without manual work: books are re-enriched on a cycle, ranked books
   first.
5. Adding another store later (Kobo, Libro.fm, …) or turning on music and games is new code in
   known places, not a redesign.
6. Live before the books hostname switch.

**Non-goals**

- Prices. None are displayed anywhere, so the Amazon 24-hour price-refresh rule does not apply.
- Click tracking, click counts or per-placement Amazon tracking IDs. Links go straight to the
  store. `ExternalLink#click_count` stays unused.
- Format choice for the reader (hardcover vs paperback vs ebook vs audio). One link per store.
- Music and games: no display and no Amazon refresh calls for them in this work. Their import-time
  Amazon enrichment stays as it is today.
- Stores beyond Amazon and Bookshop.org, and non-US storefronts.

**Anti-goals** (failures even if everything technically works)

- A link to a Kindle edition, audiobook, box set, study guide or a different book.
- A link to an old printing sold only used when a current printing exists.
- A Bookshop.org link that lands on its 404 page.
- Amazon API calls spent on music or games, or on unranked books while ranked books are due.
- A link URL that hides that it goes to Amazon (the Associates agreement forbids cloaked links).

## 4. Approaches considered

**A. Keep everything in `external_links`.** The refresher rewrites each book's Amazon row and adds
a Bookshop.org row. Least new code, but that table is a general bag of links (Wikipedia, Goodreads,
reader-submitted), has no notion of "the current buy link for this store", no unique index (47
books already have two book-level Amazon links), and nowhere natural for stock status, check
dates, admin pins or more stores.

**B. Store only a chosen "buy edition" per book and build the URLs at render.** Simplest, one
source of truth, affiliate IDs in config. But per-store facts (Bookshop.org does not carry this
ISBN so use another, when it was checked, admin pinned it) end up as columns bolted onto editions.

**C. A dedicated buy-links table, one row per item per store.** *Chosen by Shane.* The rows hold
the store, the edition and product code used, whether the store carries it, when it was checked,
and admin overrides. Pages read them with one query. It is the old site's "sales" idea without
prices, and it gives a place for every per-store fact and for future stores and domains.

## 5. Design

### 5.1 The buy-links table

A new table (name is the builder's; `buy_links` is used below), with a model in the global
namespace because it is shared across domains, like `ExternalLink`.

- `purchasable` (polymorphic, `_able` suffix per the project convention): `Books::Book` now;
  `Music::Album` and `Games::Game` later.
- `store`: enum, `amazon` and `bookshop_org` now.
- The product code the URL is built from: the ASIN for Amazon, the ISBN-13 for Bookshop.org.
- The edition the code came from (nullable: a legacy Bookshop.org code may not match a stored
  edition).
- Availability: whether the store carries it (`available`, `unavailable`, `unchecked`) and when it
  was last checked.
- Admin overrides: a pin (an admin-chosen edition or code that the refresher must not replace) and
  a hide flag (no link for this store on this book).
- One row per `(purchasable, store)`, enforced by a unique index. A per-platform or per-format
  link for games or music would need a variant column later; that is a future migration, not
  this one.

URLs are built from a store template plus the code, not stored from the API response:

- Amazon: `https://www.amazon.com/dp/<ASIN>?tag=<partner tag>`. The tag comes from the existing
  `AMAZON_PRODUCT_API_PARTNER_KEY`, so there is one name for it.
- Bookshop.org: `https://bookshop.org/a/<affiliate id>/<ISBN-13>`. The id (105133) moves into
  configuration.

Each store is one small class behind a common interface (display name, URL for a code, how to
check availability). Adding a store means adding a class and an enum value.

### 5.2 Choosing the edition (books)

One rule picks the buy edition, and both stores start from it:

1. Candidates: the book's editions with binding hardcover, paperback or mass market (the existing
   `PHYSICAL_BINDINGS`). Never ebook, audiobook, box set or omnibus; the Amazon matcher already
   refuses sets and adaptations as editions.
2. English editions only, when the book has any English candidate. The merger folds translations
   into one book, so a German or Spanish edition can sit among the candidates and can out-rank the
   English one on amazon.com. Other languages are used only when no English candidate exists (a
   book never published in English still gets a link). *Builder's-check call, see 8.*
3. Prefer candidates with a New listing in their current Amazon data.
4. Among those, the lowest sales rank (`popularity`) wins. A missing rank sorts last.
5. If no candidate has a New listing, still pick the lowest-ranked candidate. Amazon pays
   commission on third-party sales too, so an out-of-print book keeps its link rather than losing
   it.
6. Editions whose Amazon data is older than the book's latest enrichment run rank below editions
   that run refreshed, so stale data does not beat fresh data.
7. An admin pin wins over all of the above.

The pick is recomputed every time the book is enriched, replacing the write-once guard in
`attach_book_affiliate_link`. New book-level Amazon `ExternalLink` rows stop being created; the
existing 36,302 are left in place, and removing them is a later cleanup.

`B0…` ASINs are fine for the Amazon link. For the Bookshop.org step the ISBN-13 comes from the
edition's stored ISBN identifiers, or from converting an ISBN-10 ASIN (978 prefix plus check
digit).

### 5.3 Bookshop.org

For each book, try these codes in order until Bookshop.org carries one:

1. The ISBN-13 of the Amazon buy edition.
2. The old site's confirmed Bookshop.org EAN for the book.
3. The book's other physical editions' ISBN-13s, in sales-rank order.

"Carries it" is checked by requesting `https://bookshop.org/a/<affiliate id>/<ISBN-13>` through
`PageFetcher::Client`: 200 on a product page means available, 404 means not. A book with no Amazon
edition still goes through steps 2 and 3. If nothing matches, the book has no Bookshop.org link.

Checks run when the Amazon buy edition changes and otherwise on a slow re-check cycle, ranked
books first, on their own queue, at the fetcher's pace (about 4 s per page).

**Which rows render before they are checked.** An Amazon row always renders: it is built from
Amazon's own API data. A Bookshop.org row renders when it is `available`, and also when it is an
`unchecked` legacy EAN: those are the exact links the old site shows readers today, so showing them
until the check runs is no worse than the status quo, and it means Bookshop.org has ~76k links on
launch day instead of almost none. A Bookshop.org code derived from an edition renders only after a
check finds it available. A legacy EAN that a check finds unavailable stops rendering and the
fallback chain continues. The launch gate is therefore "checks started", not "checks finished".
*Builder's-check call, see 8.*

**Sharing the page fetcher.** The fetcher runs two browsers at once for every caller (Goodreads
enrichment, publisher intake, the admin `fetch_page` tool). Bookshop.org checks run one at a time
on their own capsule, so they hold at most one of the two browsers and never starve the other
callers. Ranked books (~21k) finish in about a day at that pace; the long tail takes weeks, which
is fine. *Builder's-check call, see 8.*

The 76,688 legacy EANs must be copied into the new database before the legacy database goes
offline. Where they live (a buy-links row with status `unchecked`, or an identifier) is the
builder's call; it must survive a re-enrichment and must not be mistaken for a verified identifier
by the dedup and verification work that reads `book.identifiers`.

### 5.4 Refreshing Amazon data

- **First pass:** every book is enriched (search plus AI match, the existing
  `Services::Books::AmazonProductService`), even those enriched in October and November, so that
  every book has current data and a pick made by the new rule.
- **Then quarterly:** a book is due when `amazon_enriched_at` is empty or older than 90 days.
- **Strict priority:** the scheduler always takes the next due ranked book (ranked in the default
  primary books ranking, in rank order). Unranked books are taken only when no ranked book is due.
  A book that becomes ranked is therefore picked up ahead of the unranked backlog.
- **New imports** keep enriching straight away through the existing workflow step; they do not
  wait in the queue.
- **Music and games:** no scheduled refresh. A configuration switch per domain, off for music and
  games, so turning them on later is a config change.
- **Throughput:** about two Amazon searches per book, so the ~163k-book first pass is roughly
  330,000 calls: about four days at one call a second. The Creators API rate limit, not the AI,
  sets the pace. The refresher needs its own queue with a rate limit and back-off on throttling,
  so it neither starves nor is starved by the `serial` queue. The `serial` capsule is today the
  only guard against two concurrent runs over one book each creating the same edition; whatever
  replaces it for these jobs must keep a book from being enriched twice at once.
- **One limiter for the whole Amazon account.** The Creators API quota belongs to the Associates
  account, which music, games and books share, so the limiter wraps `Services::Amazon::Client`
  for every caller, not just the refresher. Import-time enrichment (new books, Goodreads
  approvals, music and games imports) takes precedence; the refresher uses what is left. If the
  measured limit turns out far lower than one call a second, or has a daily cap, nothing in the
  design changes: the strict ranked-first order means the books that earn are refreshed first,
  and the first pass simply takes longer. The October and November books stay in the first pass.
  *Builder's-check call, see 8.*
- **Expected growth:** the books enriched so far average about 2.9 new editions each, so the first
  pass adds on the order of 350,000 editions plus their cover images. Nothing public renders
  editions.

### 5.5 What readers see

Approved with mockups on 2026-11-28 (book page option P3, cards option C2):

- **Book page:** a "Buy this book" block in the cover card on the left, under the cover and first
  published year, with one button per store: "Bookshop.org" first, then "Amazon". The card is
  sticky on desktop, so the block stays visible while scrolling; on mobile it sits above the
  title. A short "We may earn a commission" line sits with it.
- **Book cards** (`Books::CardComponent`, used by rankings, lists, author pages, search, similar
  books, recommendations, reading goals, saved searches): a small "Buy: Bookshop · Amazon" text
  line at the bottom of the card body. It must sit above the card's stretched-link overlay (the
  same `relative z-10` the list widget uses). Shane may drop it after seeing it live, so it sits
  behind one switch.
- A store with no row, a hidden row, or a row that does not render under the rules in 5.3, shows
  nothing. With no store at all, the block and the line are absent.
- Links open in a new tab with `rel="sponsored noopener"`.
- **Disclosure** in the books layout footer: "We earn a commission when you buy through links on
  this site. As an Amazon Associate we earn from qualifying purchases." plus a Bookshop.org line.
  Wording beyond the Amazon-required sentence is the builder's.
- Card pages must load buy links without a query per card.
- Book pages are edge-cached; links change at most when a book is re-enriched or re-checked, so
  that is acceptable as it is.

### 5.6 Admin

The admin book page shows each store's link: the code, the edition it came from, availability and
when it was checked. An admin can pin a different edition (Amazon) or ISBN-13 (Bookshop.org), and
hide a store's link. Pins and hides survive refreshes. No MCP tools in this work.

### 5.7 Launch

New launch-todo steps (wording is the builder's; every manual cutover step goes in
`docs/launch-todo.md`):

- Copy the legacy Bookshop.org EANs, before legacy goes offline.
- Fill the buy links from the current editions (no API calls), so links exist on day one.
- Start the Bookshop.org checks and the Amazon first pass.
- Confirm the buy block and card line render in production before the hostname switch.

## 6. Constraints

- Project conventions in `AGENTS.md`: services under `web-app/app/lib/services/`, jobs under
  `web-app/app/sidekiq/` via `bin/rails generate sidekiq:job`, generators for models, annotaterb
  on every migration, Result objects, Minitest with fixtures and Mocha, standardrb.
- A Playwright E2E test for the buy block on the book page and the card line.
- The repository is public. Docs and commit messages describe what the code does with Bookshop.org
  pages, nothing more.
- Shared tables and models reach live music and games; the migration must be safe on the shared
  production database.

## 7. Left to the builder

- Table, model, enum and column names; the store class interface.
- How the scheduler keeps the queue shallow enough that a newly due ranked book jumps ahead
  (for example a periodic job that tops up a small batch), and the exact rate-limit numbers once
  the Creators API limit is measured.
- Where the legacy Bookshop.org EANs live (5.3).
- How a 200 Bookshop.org page that exists but cannot be bought (if such pages exist) is detected.
- The Bookshop.org re-check interval.
- Whether to fix the `default_edition` sort as part of this work or as a separate small change.
- Exact markup and copy for the buy block, card line and footer, within 5.5.

## 8. Calls made without Shane

Made during the conversation or after the builder's check, for Shane to confirm or overturn:

1. Used-only editions still get the Amazon link when no edition has a New listing (5.2, rule 5).
2. The Bookshop.org fallback chain: buy-edition ISBN, then the legacy EAN, then other ISBNs (5.3).
3. Unchecked legacy Bookshop.org EANs render until checked; derived codes render only once
   checked (5.3).
4. English editions are preferred for the buy edition; other languages only when no English
   candidate exists (5.2, rule 2).
5. Bookshop.org checks hold at most one of the fetcher's two browsers (5.3).
6. One Amazon rate limiter for every caller, with import-time enrichment ahead of the refresher
   (5.4).
7. New imports enrich straight away instead of waiting in the refresh queue (5.4).
8. Disclosure: a short line by the book-page buy block plus the full wording in the footer (5.5).
9. "Bookshop.org" button before "Amazon", as on the old site (5.5).
10. Admin pin and hide live on the admin book page only, with no MCP tools (5.6).
