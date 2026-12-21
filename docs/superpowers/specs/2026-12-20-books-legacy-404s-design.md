# Books: old-site addresses that 404 after the switch-over (design)

Status: approved by Shane, 2026-12-20. Size: a small change.

## Why

The books site took over thegreatestbooks.org at about 04:55 UTC on 2026-12-21. In the first
half hour after that, more than a third of books requests returned 404. Nearly all of them were
addresses from the old site that this app has no route for: crawlers and open tabs following
links that used to work. Redirecting the ones that have a real equivalent keeps their search
value and stops the noise.

Measured 04:40–05:03 UTC from the nginx access log (the log has no host field, so the favicon
count includes music and games): `/v/table/...` 893, `/v/grid/...` 215, `/favicon.ico` 775,
`/books/<id>/ranking_details` 24, `/books/search` 8, `/authors/<id>/all_books` 3 (plus 2 on
`/authors/<id>`, 1 on `/books/<id>`), `/apple-touch-icon(-precomposed).png` 7.

## Goals

1. `/v/grid/...` and `/v/table/...` 301 to the same path and query string without the prefix.
2. `/favicon.ico`, `/apple-touch-icon.png`, `/apple-touch-icon-precomposed.png` answer on the
   books host.
3. Legacy id addresses for merged books and authors redirect to the record they were merged into.
   `/books/<id>/ranking_details` reaches the book page. `/authors/<id>/all_books` reaches the
   author's all-books page.
4. Link-preview fetchers (iMessage) get the page, not the unsupported-browser 406. The 404 page
   returns 404 to every user agent.
5. Book pages carry a self-referencing canonical link.

## Non-goals

- `/books/search`: every query in the window was spam ("temu 607...", Chinese SEO strings). The
  new search is noindex anyway; a 404 gives spammers nothing. Left as 404.
- `/women/the-greatest/<genre>/books/page/<n>` (and the other collections): the routes exist; the
  404s are pages past the end (satire by women has one page now). Legitimate.
- `/user_book_actions/index` (POST), `/users/auth_status`, `/__/firebase/init.json`,
  `/assets/favicon/...`, `/changesets/new?...`: old-site JavaScript and forms in tabs still open.
- `/rc/3`, `/rc/47`, `/rc/50/...`: old ranking-configuration ids that do not exist here.
- `/the-greatest/...` with a retired category or country: legitimate 404s.
- `.turbo_stream` paging addresses (Googlebot): 406 from the format; Google drops a 406 as it
  drops a 404. Left alone.
- Music and games favicons: both 404 at the root today too (music links digested asset paths,
  games links none). Untouched.
- Canonical links on author and list pages: same gap as book pages, left for a follow-up.
- Cloudflare rules: out of scope (separate private repo).

## Approaches

- **`/v/` prefix.** Chosen: one catch-all redirect route per books host, constrained to the two
  view types the old site emitted (`grid`, `table`; its `BookListViewComponent` had no others),
  declared after the existing `v/:view_type/lists...` and `v/:view_type/searches...` routes so
  those keep winning. Rejected: enumerating every old shape (the old site wrapped root, paging,
  filters, collections, rc, rankings, global canon and lists in the same optional scope; one
  strip covers all of them); resolving the final target through the app's own category
  canonicalisation (needs the database in a route; the second hop on renamed categories is
  acceptable per the brief).
- **Icons.** Chosen: route-level 301s on the books host to the stable, undigested files in
  `public/icons/books/`. Rack-level, no session, no cookie; Cloudflare caches `.ico`/`.png`
  301s by default. Rejected: serving the file with a 200 from a controller (saves one hop but
  needs a cookie-free controller and explicit cache headers); nginx `location` blocks (nginx does
  not have the files, and the change would need an nginx image deploy).
- **Merged records.** Chosen: the two legacy controllers follow `record_redirects` when the id is
  not found. Rejected: leaving them (all five author 404s in the window were merged authors with a
  redirect row; about 3,900 merged books' indexed `/books/<id>` URLs 404 the same way, by the dev
  database's count).

## Design

**`/v/` routes** (books domain block, end of the legacy section):
- `GET /v/:view_type` (grid|table) → `/` (old root).
- `GET /v/:view_type/*rest`, `format: false`, view_type grid|table → strip `/v/<view>` from
  `request.path` (keeps the original encoding), append the query string if present. Cheap shapes
  that would otherwise hop twice go straight to their final page: `the-greatest-books` and
  `page/1` → `/`; `<collection>/the-greatest-books` and `<collection>/the-greatest/books`
  (optionally `/page/<n>`) → `/<collection>(/page/<n>)`.
- Replaces `v/:view_type/:collection` and `v/:view_type/:collection/*rest`, which today send
  `/v/table/women/the-greatest/satire/books` to `/women` and drop the filter.

**Icons** (books domain block): `favicon.ico` → `/icons/books/favicon.ico`; `apple-touch-icon.png`
and `apple-touch-icon-precomposed.png` → `/icons/books/apple-touch-icon.png`. All 301.

**Legacy ids:**
- `Books::LegacyBooksController#show` and `Books::LegacyAuthorsController#show`: on a missing id,
  follow `RecordRedirect` (`item_type` `Books::Book` / `Books::Author`) from `from_id` to `to_id`
  until a live record is found; a `nil` `to_id` (deleted) or a chain that does not end on a live
  record is a 404. Guard against a cycle with a hop cap.
- `books/:id/ranking_details` → the legacy book redirect (inside the same optional rc scope as
  `books/:id`).
- `authors/:id/all_books` → the author's all-books page (`/author/<slug>/all-books`), not the
  author page.

**Browser check** (`ApplicationController`): `allow_browser versions: :modern` gains an `unless:`
predicate. It is true for known link-preview user agents (the iMessage UA carries
`facebookexternalhit`, `Facebot` and `Twitterbot`; the useragent gem reads it as Safari 9.0.1, not
a bot) and in `ErrorsController`, so the 404 page is a 404 for old user agents too.

**Canonical** (`books/books/show`): `content_for :canonical_url` with `request.base_url +
book_path(@book.slug)`, which is never rc-prefixed and never carries a query string. The layout
already renders it, and `og:url` follows it.

**Docs:** `docs/features/record-merge.md` "Redirects (books)" gains a line that the legacy
`/books/<id>` and `/authors/<id>` addresses follow `record_redirects`.

## Tests

Failing test first for each redirect: integration tests on `dev-new.thegreatestbooks.org`
asserting status and `Location` only. Also: lists/searches `/v/` routes still go to their own
targets; non-`grid|table` view types are not redirected; music host `/favicon.ico` unchanged; a
merged author/book id redirects to the survivor, a deleted one 404s; the preview UA gets 200 and
an old Chrome UA on a dead URL gets 404; the book page's canonical (asserted on the `<link
rel="canonical">` href only, as behaviour, not copy).

## Left to the builder

Exact list of preview-fetcher tokens; where the predicate lives; route placement details within
the legacy block.
