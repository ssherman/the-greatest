# Book cover enrichment

Date: 2026-12-02. Books only.

## Why

The books site is close to launch, and a book with no cover shows the 📖 placeholder on its page,
on every card and in every list. Shane wants covers on the books people will look at most: ranked
books first, best rank first, then the books readers have put on the most user lists. He asked us
to find those books and launch enrichment jobs, or find covers some other way.

## What production holds (measured 2026-12-02/03, read-only, over SSH)

Default primary ranking configuration: 8 ("May 2026"). 163,928 books; 54,925 have a primary image.

**Ranked books (21,314)**

- 837 have no cover. The top 1,000 all have one; 200 in the top 5,000 do not, 362 in the top 10,000.
- Amazon has already been tried on 825 of the 837: 60 in October, 557 in November, 208 so far in
  December (the refresh sweep runs ranked books first). Running Amazon again will not cover them.
- 192 of the 837 have an Amazon edition that carries a cover. Every one is an ebook, audiobook,
  `other`, `leather_bound` or `library_binding` edition. `AmazonProductService#attach_book_cover` takes
  the book's cover only from hardcover, paperback or mass market editions, so those covers are never
  used for the book.
- The rest are mostly Dutch, Greek, Hebrew, Croatian and Polish poetry and classics Amazon does not
  sell. 383 have a Goodreads id (250 of those have only a legacy Goodreads page row, which holds no
  HTML; 127 have no page row at all), 392 an Open Library id, 308 an ISBN.

**Books on user lists**

- 161,907 books are on at least one user list. 107,118 of them are unranked and have no cover.
- Counted by distinct users: 19,391 unranked, coverless books are on the lists of 2+ users, 2,494 on
  5+, 452 on 10+, 38 on 25+.
- 18,977 of the 19,391 have never been through Amazon. 19,183 have a Goodreads id, 17,535 an ISBN.
- The Amazon refresh sweep (`Books::AmazonRefreshDueQuery`) does ranked books first, then unranked
  books **in id order**. It is still in its ranked first pass (12,503 ranked books due) and runs about
  2,000-2,400 books a day, well under its 10-a-minute ceiling because Amazon 429s pause it. 142,581
  unranked books are due after that, so in id order the user-list books are reached over roughly two
  months.
- `user_list_items` holds 3,297,288 book rows; counting distinct users per book over all of them takes
  1.4 s.

**Covers that are not covers**

- 558 book primary images are under 150px wide (224 on ranked books).
- 311 of them are the same 60×40 GIF of 1,015 bytes, a "no image available" graphic. 194 came in with
  the July legacy migration; **117 were attached in October and November**, so Amazon enrichment is
  still saving it today. Another 15 are 110×1 JPEGs. Because they count as covers, they block a real
  one (Amazon never replaces an existing primary image) and hide those books from every "no cover"
  count above.
- About 230 are real covers that are simply small, like the Goodreads cover of *Het Dwaallicht*
  (about 100px wide).

**The by-hand trial (four ranked books, nothing written)**

| Book | Tried | Result |
|---|---|---|
| *The Moonlight Sonata*, Ritsos | Goodreads page through `fetch_page`, `og:image` | Right book, 2032×2835 |
| *Will O' The Wisp*, Elsschot | Same, legacy Goodreads id | Right book, about 100px wide |
| *Luka*, Šoljan | Open Library cover by ISBN (404), two web searches | Nothing |
| *That's How It Was*, Ginzburg | Web search | Nothing; the book is a duplicate of 74103 *The Dry Heart* |

Goodreads book pages carry the cover in `og:image`, on
`m.media-amazon.com/images/S/compressed.photo.goodreads.com/books/...`. A not-found page carries the
Goodreads logo (`s.gr-assets.com/assets/facebook/goodreads_wide-...png`) instead. Web search returns
pages and text, not image addresses, so it is a poor way to find covers.

## Goals

1. Every ranked book shows a real cover where one can be found, best rank first.
2. Then the unranked books readers list most, in order of how many distinct users list them.
3. No placeholder graphic or degenerate image is ever saved as a cover again, from any source.
4. A small real cover is kept (Shane: "low quality is better than no image") but displays without
   being stretched, and can be replaced by a bigger one later.
5. Agents work only the books machines could not cover, and never redo a book.

## Non-goals

- Music, games and movies. The shared `Image` model and `Services::Amazon::BaseProductService` keep
  their current behaviour for those domains.
- Merging duplicates. An agent that finds one flags it for the existing duplicate review.
- Replacing covers that are big enough but wrong. Nothing here looks at existing covers above the
  size floor.
- Open Library covers. The trial got a 404 for the one book tried, and the Open Library data service's
  own boundary is "no covers". Revisit only if the agent queue turns out to need it.
- Upscaling small covers (super-resolution or similar).
- A new admin page. The existing enrichment queue page and the ledger are where this shows up.

## Anti-goals (a failure even if it works)

- A cover of the wrong book, or of a box set or omnibus that contains the book, attached with no way
  to tell where it came from.
- Spending the shared Goodreads fetch budget so hard that new imports stall behind the sweep.
- Agents spending web searches on books a Goodreads page or an edition we already hold would have
  covered.
- A cover an admin chose being replaced by an automatic source.

## Constraints

- Goodreads fetches go through `Books::Goodreads::FetchGate`: one at a time, 15 s apart, 1,500 a day,
  shared with imports and the Goodreads workflow step. Only the `goodreads_fetch` capsule reserves.
- Amazon refresh is paced by its own limiter and the 429 pause; nothing here raises its rate.
- Development images are broken (the dev database is a production restore whose blob keys name the
  production bucket), so blob-downloading checks happen in production only. Tests stub downloads.
- Long work runs in Sidekiq, not in a request or a rake loop.
- Agent web search is capped at roughly 200 calls a session.

## Approaches

**A. An automatic cover sweep, with the agent queue for what's left (chosen).** Goodreads page covers
are read by the parser and stored; a paced sweep tries cheap sources in priority order; a `books.cover`
enrichment queue type hands agents only what the sweep gave up on. Biggest build, but every piece
reuses existing machinery and agents spend effort only where a search is needed.

**B. The agent queue does everything after Amazon.** No sweep and no parser change; agents fetch
Goodreads pages themselves. Smallest build that still reaches the hard books, but every Goodreads cover
costs an agent turn and an interactive-priority fetch: fine for ~1,000 ranked books, far too slow for
19,000 user-list books.

**C. Automatic only, no agent tool.** A without the queue type. Leaves the foreign-language tail
(likely a few hundred ranked books) on the placeholder.

Shane chose A.

## Design

### 1. One way to attach a book cover

A books service (name is the builder's; `Services::Books::Covers::Attach` below) that every automatic
path uses to put a cover on a `Books::Book` or a `Books::Edition`:

- Input: the target, an image source in one of three forms (a URL to download; raw bytes with a
  content type, which is what `Books::MigrateCoverImageJob` reads from the legacy R2 bucket; or an
  existing `Image` to copy from an edition), and a `source` name (`amazon`, `amazon_edition`,
  `edition`, `goodreads`, `legacy_migration` as the job stamps today, `agent`, `admin_mcp`).
- Downloads with `Down` when given a URL (10 MB cap, as `attach_primary_image` does), checks the
  content type against `Image::ALLOWED_CONTENT_TYPES`, and reads width and height from the file before
  saving.
- **Refuses** an image narrower than 80px or shorter than 80px, or with a height/width ratio outside
  0.5-3.0. This catches the 60×40 GIF, the 110×1 JPEGs and the 100×500 strips. Refusal is an outcome,
  not an error.
- Writes width and height into the blob's metadata, so the page can read them without a later
  analysis pass.
- **Replacement rule.** A target with no primary image gets the new one. A target whose primary image
  is under 200px wide (an *upgradeable* cover) gets the new one only if the new one is wider; the old,
  smaller image is destroyed. A primary image at or above 200px is never replaced by an automatic
  source. A primary image whose `metadata["source"]` is `admin` or `admin_mcp` is never replaced by an
  automatic source, whatever its size. A primary image with no recorded width (legacy rows not yet
  analyzed) counts as not upgradeable. The one explicit override is the admin tool (section 8).
- Records `source` and the origin URL in `Image#metadata`.
- Serialises per target the way `Books::MigrateCoverImageJob` does (transaction-scoped advisory lock
  keyed on the target, re-check under the lock), so two paths cannot both attach.
- Returns the outcome (`applied`, `nothing_to_apply` when the existing cover wins, `refused` with
  reason `too_small`/`bad_shape`/`bad_type`, `failed` on a download error) with
  `{source, url, width, height, replaced_image_id}`. **It writes no ledger row itself.** Only the sweep
  (section 6), the agent queue (section 7) and the admin tool (section 8) write `books.cover` ledger
  rows. Amazon, the Goodreads step and the legacy job leave their trace in `Image#metadata["source"]`
  and their own logs; at 2,000+ Amazon runs a day, a row per run would be ~160k rows per refresh
  cycle that nothing reads.

Callers:

- `Services::Books::AmazonProductService`: both the edition cover (`persist_match`) and the book
  cover (`attach_book_cover`) go through it. Music and games keep `attach_primary_image` unchanged.
- `Books::MigrateCoverImageJob` (the legacy sync brings covers of new books through it), so the
  placeholder GIF stops arriving from legacy.
- The Goodreads workflow step (section 4), the sweep (section 6), the agent queue (section 7) and the
  admin tool (section 8).
- `Admin::ImagesController` stamps `metadata["source"] = "admin"` on a book or edition image when an
  admin uploads it (`create`) and when an admin makes an existing image primary (`set_primary`,
  `update` with `primary`), so automatic sources never overwrite a human's choice. It does not go
  through the floor: an admin may upload what they like. Covers admins chose before this ships carry
  no source; there are few, and they are accepted as unprotected.

### 2. Clean out the junk

A rake task, `books:covers:remove_junk[dry_run|apply]`, that finds `Books::Book` and `Books::Edition`
images whose blob fails the section 1 floor (by recorded width and height; a blob with no recorded
dimensions is skipped and counted), prints counts by size and source month, and with `apply` destroys
them in batches on a Sidekiq job. Books that lose their only cover become candidates for the sweep.
Runs in production after the deploy that ships section 1, so new junk cannot arrive behind it. Goes in
`docs/launch-todo.md`.

### 3. Amazon

- **Edition cover fallback.** `attach_book_cover` keeps preferring the best-selling physical edition
  that has a cover. When none has one, it takes a cover from this run's other editions in this order:
  ebook, `other`, `leather_bound`, `library_binding`, audiobook (square art last). Through section 1,
  so a small or junk image is refused. This only sees the editions Amazon returns in that run, and the
  refresh interval is 90 days, so it is for future runs. The 192 ranked books that already hold such
  an edition cover are covered at once by the one-off promotion in section 6 (rollout step 1).
- **Sweep order.** `Books::AmazonRefreshDueQuery#unranked_due` orders unranked books by how many
  distinct users have the book on any user list, most first, then by id. Ranked books keep strict
  priority.

### 4. Goodreads covers

- `Books::Goodreads::BookPage` reads the page's `og:image` and keeps it as `cover_url` in its facts
  only when it is a Goodreads book photo (host `m.media-amazon.com` or `i.gr-assets.com`, path
  containing `compressed.photo.goodreads.com/books/` or Goodreads' own book image path). The logo, the
  `nophoto` placeholder and anything else is nil. Bump `BookPage::VERSION`.
- `books_goodreads_pages` gets a nullable `cover_url` column, written by `GoodreadsPages::FetchPage`
  and by `Reparse` from stored HTML. Fetched pages already hold their HTML, so a reparse fills
  `cover_url` without fetching. Legacy rows (no HTML) get it only on a refresh fetch.
- The Goodreads workflow step, after a match it applies, attaches `cover_url` to the book through
  section 1 with source `goodreads`. New books then get a cover from Goodreads at no extra fetch.
  Amazon runs after Goodreads in the workflow; the replacement rule means a large Goodreads cover
  stays and a small one can still be upgraded by Amazon.

### 5. User-list counts

A nullable integer column on `books_books` (name the builder's; `user_list_users_count` below):
distinct users with the book on any of their user lists. A daily Sidekiq cron job recomputes it in one
set-based UPDATE (the aggregate is 1.4 s over 3.3M rows today). Day-old counts are fine for ordering:
user lists come from the weekly legacy sync until launch. Sections 3, 6 and 7 order by it.

### 6. The cover sweep

A paced Sidekiq job pair (scheduler plus per-book worker, like the Amazon refresh pair), off by default
behind an ENV switch (`BOOKS_COVER_SWEEP_ENABLED`), with its numbers in Rails config.

**Which books.** Titled, non-provisional books with no usable cover (no primary image, or an
upgradeable one per section 1) that Amazon has already tried (`amazon_enriched_at` set). A book
Amazon has not reached yet waits for Amazon: the Amazon cover is free of Goodreads budget and usually
larger.

**Each book is swept once.** The sweep's mark is its own ledger row: kind `books.cover`, mode
`sourced`, provider `sweep`. A book with such a row is not swept again unless one of its inputs is
newer than its latest sweep row:

- an edition image created after it;
- the book's Goodreads page row updated after it (a reparse filled `cover_url`, or a refresh fetch);
- the book's `books_work_goodreads_id` identifier created after it.

Nothing else re-opens a book: a new Amazon run attaches its own cover directly and needs no sweep.
`books:covers:resweep[ids|all]` re-opens books by hand. This keeps the shared Goodreads budget from
being spent twice on one book (anti-goal 2) and makes "never redo a book" checkable from the ledger.

**Order.** Ranked books by rank, then unranked books by `user_list_users_count` descending. Unranked
books on no user list are out of scope for the sweep. A config minimum, default 1 user, sets that
line; lowering it to 0 takes them in later.

**One-off edition promotion.** `books:covers:promote_edition_covers[dry_run|apply]` runs step 1
below alone (no network) over every book with no usable cover, writing no sweep row (so the full sweep
still visits the book later if it stays coverless). It ships in rollout step 1 and covers the ~192
ranked books whose unused edition covers were measured above, ahead of the sweep.

**Per book, cheapest first, stopping at the first cover attached:**

1. An edition cover we already hold (any binding, in the section 3 order). No network beyond R2.
2. The `cover_url` of the book's Goodreads page row, if the row has one (fetched pages, after the
   reparse in section 4).
3. A Goodreads fetch for a book with a Goodreads id whose page row is legacy or missing (refresh fetch
   through `GoodreadsPages::FetchPage`), within the sweep's daily fetch cap, then step 2.

**The Goodreads page must pass the page check first (Shane, 2026-12-05).** Most of these ids came
from the legacy site (260 of 349 on coverless ranked books, 17,943 of 19,225 on the coverless
user-list books), and the Goodreads workflow step already treats a known id as unreliable. Before
using a page's `cover_url`, the sweep runs `Services::Books::GoodreadsEnrichment::PageCheck`, the
same check the Goodreads step runs: authors agree, the title agrees with the book's title or one of
its alternate titles, and the page is not a derivative, study aid or set.

- Passes: the cover goes through section 1 with source `goodreads`.
- Fails on anything **except** the title (`author_mismatch`, `derivative`, `study_aid`, `set`): the
  cover is not used and is not offered to agents.
- Fails **only** on the title (`title_mismatch`, typically a translated title such as *Will O' The
  Wisp* against *Het Dwaallicht*): the cover is not attached. The sweep row records it as a lead
  (`{goodreads_book_id, page_title, cover_url}` in its facts), and the agent queue hands that lead to
  the agent (section 7), who confirms or rejects it by looking at it, without a web search.

Each book ends with exactly one sweep row: `applied`, or `nothing_to_apply` with a reason naming the
last source tried (`no_goodreads_id`, `goodreads_no_cover`, `page_check_failed`, `title_lead`,
`all_refused`). Its facts list every
attempt in order (source, URL, section 1 outcome and refusal reason), so the row explains the whole
run. A refresh fetch of a found legacy page that now says not-found leaves the page row found
(`GoodreadsPages::FetchPage` keeps a verified answer), so it is recorded as `goodreads_no_cover`;
`FetchPage` is not changed. A Goodreads block or fetcher outage ends the run for that book without a
row, so it is tried again.

**Budget.** The sweep's Goodreads fetches run on the `goodreads_fetch` capsule and take turns at the
same `FetchGate`, under a daily sub-cap of their own (config, default 1,000), so imports keep at least
500 a day. The ranked tier needs at most ~400 fetches; the user-list tier needs a fetch only for books
Amazon and the stored pages missed.

### 7. The agent queue: `books.cover`

A new `Services::EnrichmentQueue::Type` for books, registered beside origin, categories, book facts and
author facts, worked with the existing tools (`claim_enrichment_items`, `submit_enrichment_item`,
`skip_enrichment_item`). No new MCP tool is needed for the queue.

- **Candidates:** books with a sweep row (section 6) that still have no usable cover, whatever that
  row's outcome: a book the sweep left with a small cover is treated the same as one whose small cover
  was already there. Scope `ranked` or `all`. The queue's own request rows stop a book being offered
  twice.
- **Priority:** books with no cover before books with an upgradeable one, within the scope. Within
  each: rank for ranked books, then `UNRANKED_PRIORITY` plus a term that puts more users first. Agents
  spend their searches on a missing cover before an upgrade.
- **Payload:** book id, title, subtitle, authors, first published year, language and country if known,
  every work and edition identifier, the Goodreads page row's facts if any, the public book URL, and
  what was already tried (the ledger rows). When the sweep left a title-only lead (section 6), the
  payload carries it as `lead` (`goodreads_book_id`, `page_title`, `cover_url`), and the prompt tells
  the agent to judge the lead first: if the image is this book's cover, submit `lead.cover_url` with
  the Goodreads page as the source; if not, search as usual. Books with a lead sort ahead of books
  without one at the same priority, since they are cheap to finish.
- **Answer:** `{image_url, source_page_url}`; or `{duplicate_of_book_id}` when the agent finds the book
  is the same work as another catalogue book. `sources` carries the page(s) the agent relied on.
- **Apply:** `image_url` goes through section 1 with source `agent` (the floor and replacement rule
  apply; a refused image fails the row with the reason so it can be re-queued). `duplicate_of_book_id`
  calls `Services::DuplicateCandidates::Flag` and closes the row with no cover. `DuplicateCandidate`'s
  `source` enum has no agent value today (`identifier_collision, external_key_collision, ai, human,
  bulk_verify, ol_backfill`); add `agent`, with its label and filter, so these pairs can be told
  apart from the AI finder's. The ledger row is the queue's usual one (mode `agent`).
- **Prompt** (`config/mcp/books/prompts/enrichment/cover.md.erb`): the cover must show this book (title
  and author legible on the image, or the page it came from names this exact book). Any edition of
  the work is acceptable, original-language editions included. Never a box set, omnibus, study guide,
  film poster, author photo or AI-generated image. Prefer the largest image the page offers. Look at
  the image before submitting. Start from the identifiers in the payload (Goodreads, Open Library,
  publisher and national-library catalogues) before spending a web search. Skip, with a reason, when no
  cover can be found.

### 8. An admin tool for one-off covers

`set_book_cover(book_id, image_url, source_page_url)` on the admin MCP server, for "fix this book's
cover" outside the queue. Goes through section 1 with source `admin_mcp`; because it is an explicit
admin action it replaces any existing cover, not only an upgradeable one. The replaced image is
**kept** as a non-primary image (not destroyed), so a wrong replacement is undone in admin with "set
primary". It writes a `books.cover` ledger row (mode `agent`, provider `admin_mcp`) with the replaced
image id. The floor still applies.

### 9. The book page

`app/views/books/books/show.html.erb`, using the primary image blob's recorded width:

- width 200px or more, or unknown: as today.
- 80-199px: the same grey 2:3 box the placeholder uses (`bg-base-300`, same max widths), with the
  cover centred inside it at its own width, never stretched.
- (Under 80px cannot occur after sections 1 and 2.)

Cards, lists and the profile shelves keep today's rendering: they show covers at thumbnail size.

### 10. Launch steps

Added to `docs/launch-todo.md` in the PRs that need them: run `remove_junk` (dry run, then apply) after
section 1 deploys; run the reparse that fills `cover_url` for fetched pages; enable the sweep; fill the
`books.cover` queue (`enrichment_queue:fill[books.cover,ranked,...]`) once the sweep has finished the
ranked tier, then work it with an agent; later fill with `all`.

## Rollout order

1. Section 1, section 2, section 3's edition fallback and the one-off edition promotion (section 6):
   stops new junk, removes the old, and covers the ~192 ranked books that hold an unused edition cover.
2. Section 5 and section 3's sweep order: the user-list books reach Amazon in the right order.
3. Section 4: Goodreads covers on new books and stored pages.
4. Section 6: the sweep.
5. Sections 7 and 8: agents for the rest.
6. Section 9 can ship with step 1; it only reads recorded widths.

## Calls made while writing this (not individually confirmed by Shane)

- Open Library covers are out; the admin `set_book_cover` tool (section 8) is in.
- An agent that finds a duplicate flags it (new `agent` source on `DuplicateCandidate`); nobody merges
  here.
- Cards, lists and shelves keep today's cover rendering; only the book page changes.
- Only the sweep, the agent queue and the admin tool write `books.cover` ledger rows; Amazon, the
  Goodreads step and the legacy job record the source on the image only.
- Each book is swept once, re-opened only by a newer edition image, Goodreads page row or Goodreads
  id, or by hand.
- Agents get coverless books before upgradeable ones, and books with a Goodreads lead first within a
  priority.
- An automatic upgrade destroys the smaller image; an admin tool replacement keeps the old one as
  non-primary.
- `set_primary` in admin also protects a cover from automatic replacement; covers admins chose before
  this ships are not protected.
- The sweep keeps at most 1,000 Goodreads fetches a day (config), leaving at least 500 for imports.
- A one-off `promote_edition_covers` rake covers the ~192 ranked books right away, before the sweep
  exists.

## Left to the builder

- Class, column and job names; how the sweep's scheduler batches.
- Whether `user_list_users_count` is a column on `books_books` or a side table, given the daily rewrite.
- How the sweep's daily Goodreads sub-cap is counted (a Redis counter beside the gate, or the ledger).
- Exact `og:image` host and path checks, against the stored HTML of real fetched pages.
- Whether `remove_junk` also purges the blobs from R2 or leaves that to Active Storage's purge.
- Tests: Minitest throughout with downloads and fetches stubbed; the book page rule is a view or
  component test on recorded widths. The show page is not a new page, so an E2E test is the builder's
  call (dev images do not load, so an E2E check can assert markup only).
