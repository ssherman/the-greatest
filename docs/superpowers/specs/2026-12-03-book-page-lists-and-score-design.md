# Book page: lists by weight, and the raw score — design

Small change. The public book page (`/book/:slug`, `Books::BooksController#show`) and the public
books API (`/api/v1/...`).

## Why

A reader on Discord asked to see a book's raw ranking score. Shane also thinks the "Appears on N
lists" card looks randomly ordered. It isn't: it sorts by the book's position on each list (lists
where the book is #1 first), then by list name, and the position is never shown. Sorting by list
weight shows which lists count most, and that is the order the API's book-lists endpoint already
uses.

## Goals, non-goals

- **Goal:** the book page shows the book's rank, raw score and list count near the title, and the
  lists card sorts heaviest first with each list's weight and the book's position on it.
- **Goal:** every API response that returns a book or author `rank` also returns its `score`.
- **Non-goals:** a score on the rankings page or other book collections on the site; a breakdown
  of how many points each list contributed; renaming "weight" (Shane: "weight is fine").
- **Unchanged:** the "Add to list" and "Rate" widgets (design and place), the star-rating summary
  line, the rest of the page.

## Approaches

**Lists query (Claude's pick; Shane didn't object).**
1. **One shared query for the page and the API (picked).** Move the weighted query out of
   `Api::V1::Books::BookListsController#listings_for` into a shared query object under `app/lib/`,
   used by the book page and `/books/:slug/lists`. The page and API drifted apart once already
   (position vs weight); one query means one sort rule.
2. A second query in `Books::BooksController`. A smaller change, but there would be two sort rules
   that can drift again.

**Score in the API (Shane picked 1).**
1. **Rank and score travel together (picked).** Each endpoint currently hands `BookResource` and
   `AuthorResource` `params: {rank: …}`. Replace that with one param carrying both rank and score,
   so no endpoint can pass one without the other. A separate `score` param could be left off one
   call site, and the resource would then fall back to the *primary* ranking's score on a
   named-configuration route: a wrong number with no error.
2. A separate `score` param beside `rank` at each call site. Ruled out for the reason above.
3. The resource looks the score up itself. Ruled out: one query per book on every collection page.

## Design: book page

The agreed mockup (Ulysses, real data) is
`/home/shane/dev/the-greatest/.superpowers/brainstorm/148746-1796357989/content/combined-v3.html`.
It sits in the main checkout's gitignored `.superpowers/`, so it is not in this branch. Build it
with the UI Engineer agent, daisyUI 5 and Tailwind 4 only.

**Rank, score, lists boxes** (daisyUI `stats`), under the author line, replacing the "The Nth
greatest book of all time" sentence:

| Box | Value | Third line |
|---|---|---|
| Rank | `#1` | "of 21,249 books" (ranked items with a rank in this configuration) |
| Score | `3,873.16` (two decimals, as stored) | "how scores work" → rankings page, scoring section |
| Lists | `111` (rows in the lists card) | "see the lists" → `#lists` anchor on the card |

- **Every box must have a third line.** daisyUI's `.stat` is a grid whose rows stretch to the
  tallest box, so a box with two lines drops its number below the others (Shane caught this in
  v2). Shane rejected "86 with weight" as the Lists box's third line.
- Vertical on phones, horizontal from `sm` up.
- No boxes when the book has no rank in the configuration.
- Under a user's ranking (`/rc/:id/...`) all three figures are that ranking's.
- Then the star-rating line, then the existing widgets, unchanged.

**Lists card** (`id="lists"`, with a scroll margin for the sticky navbar):

- Heading stays "Appears on N lists". Under it, one line saying heaviest first and what weight
  means, with an "About weights" link to the rankings page's "How a list earns its weight" section.
- Rows: only active lists that feed the current configuration (as today). Sorted weight
  descending, nulls last, then list name, then list id.
- Each row: list name as a plain underlined `link` (not `link link-hover`, which hides that it is
  a link), the list's source and year beneath, and on the right a `badge badge-primary badge-sm`
  reading "Weight N%" (as on the lists page) with "#P of C" under it when the book has a
  position. C is the list's item count, counted in one batched query. A list with no weight yet
  gets no badge.
- **The first 25 rows always show.** The rest go inside a native `<details>` labelled "Show all
  N lists", with no JavaScript, because the page is edge-cached. Only 226 of 21,249 ranked books
  are on more than 25 lists (median 1, 90th percentile 4), so most pages never show the button.
- Weight-0 lists (they add nothing to the score; 25 of Ulysses's 111) fall last through the sort.
  No special treatment.

## Design: API

- `BookResource` and `AuthorResource` gain `score`, directly after `rank`: a JSON **number**
  (`3873.16`, via `to_f`), or `null` exactly when `rank` is null. Rails encodes `BigDecimal` as a
  string by default.
- Same source as `rank` everywhere: the named configuration's score on
  `/ranking_configurations/:id/...` routes, otherwise the primary's. Book call sites: books
  index and show (both route forms), category books, author books, discover, list items, my list
  books, book search and similar books. Author call sites: authors index and show, author search.
  Search and similar have no ranked row in hand and use the resource's own primary lookup, which
  must return both values from the same `RankedItem`.
- `config/api/v1/openapi.yaml`: add `score` to the `Book` and `Author` schemas
  (`type: [number, "null"]`), in `required`, in key order.
- `/books/:slug/lists` keeps its shape. Within equal weights its order changes from list id to
  list name (the shared query).
- MCP tools call the API, so they pass `score` through with no change.

## Builder's calls (made by Claude, not decided by Shane)

- Where the shared query object lives and what it is called.
- Whether the boxes and the lists card become ViewComponents or stay in the view.
- The section anchors on the rankings page (`Rankings::PageComponent` is shared by every domain,
  so new `id`s on its headings are harmless). The current sentence-based copy there may need no
  change.
- Caching the "of N books" count, if it shows up in timings.
- Exact explainer copy under the card heading.

## Testing

- Controller tests: behaviour only (status, rows ordered by weight, 25-row cut-off present or
  absent, no boxes when unranked). No copy assertions.
- API tests: `score` present, numeric and equal to the `RankedItem` on every call site above,
  null with a null rank, the named configuration's value on nested routes.
- Playwright E2E for the book page: boxes visible on a ranked book, "see the lists" scrolls to
  the card, lists in weight order, "Show all" reveals the rest.
