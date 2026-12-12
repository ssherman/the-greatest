# Book covers

How a book gets a cover image, which sources are tried in which order, and what stops a good cover
being replaced by a bad one. Books only. Spec: `docs/superpowers/specs/2026-12-02-book-cover-enrichment-design.md`
(where the two disagree, this page and the code win; several decisions changed during the build). Launch
steps: `docs/launch-todo.md` section 4, steps 30 to 34.

Covers had no quality bar before this: any image from any importer became the primary image, so the
catalogue held about 312 book placeholders at 60x40 and about 14 slivers at 110x1 (edition images hold about 1,504 and 25 more).

## One rule path

Every automatic cover goes through `Services::Books::Covers::Attach`; nothing else creates a primary
image for a book or edition except the admin image form (below). It gets the bytes (a URL, an IO, or an
existing image), decides what they are, applies the size rules and then decides under a per-target
Postgres advisory lock whether they become the primary image. It returns `applied`, `nothing_to_apply`,
`refused` or `failed`. Network and storage errors are `failed`, never raised.

- **Type is sniffed from the bytes** (Marcel, magic bytes only, no declared type), and must be one of
  `Image::ALLOWED_CONTENT_TYPES`. A CDN that labels a JPEG `application/octet-stream` is accepted; an
  error page labelled `image/jpeg` is refused (`bad_type`). Downloads are capped at 10 MB.
- **Downloads are guarded** (`Services::Books::Covers::SafeDownload`, the one downloader for every URL source): http/https on ports 80 and 443 only, no userinfo, and every resolved address must be public (loopback, private, link-local, CGNAT and other reserved ranges are refused, IPv4-mapped and NAT64 forms included). The connection goes to the validated address, redirects are followed by hand (at most 3) with every hop re-checked, and the body is streamed under the cap with timeouts (5 s open, 10 s read, 30 s overall). Callers only see `blocked_address`, `too_large` or `download_failed`; the detail is logged server-side without the URL.
- **The size floor** (`Services::Books::Covers::Rules`): both sides at least 80px (`too_small`) and
  height/width between 0.5 and 3.0 (`bad_shape`).
- **Upgradeable** means the primary image is under 200px wide, was not set by hand, and has a recorded
  width. A book whose cover is not upgradeable is left alone before any download happens
  (`existing_cover_kept`), because the sweep and the Amazon refresh would otherwise pay a download and a
  storage round trip for every already-covered book. An image with no recorded width counts as usable.
- **Protected sources** are `admin` (the admin image form) and `admin_mcp` (the `set_book_cover` tool):
  never replaced by an automatic source.
- **The replacement rule**: no cover, apply. A new image replaces the current one only when the current
  one is upgradeable and the new one is wider; the old image is destroyed. With `override: true` (the
  admin tool only) the new one always wins and the old image is kept as a non-primary image.
- **The same `source_url`** as the current primary image is `nothing_to_apply` (`same_url`), so retries
  cost no work.
- **Provenance** lives in `Image#metadata`: `source`, and where known `source_url`, `source_page_url`
  (agent and admin tool), `source_edition_id` (edition copy) and `legacy_blob_key`. Width and height are
  on the blob metadata. The `source` values: `amazon`, `amazon_edition`, `legacy_migration`, `goodreads`,
  `edition`, `agent`, `admin_mcp`, `admin`.
- **The ledger**: attempts the sweep, the agent queue and the admin tool want to remember are
  `Enrichment` rows of kind `books.cover`, written by `Services::Books::Covers::Ledger.record`. Providers:
  `sweep` (one row per finished sweep book), `agent` (an answer from the queue), `admin_mcp`. Amazon,
  legacy and the Goodreads step write no row.

## Sources, in the order a book meets them

| Source | When | Notes |
|---|---|---|
| Legacy migration | `Books::MigrateCoverImageJob` during the data migration | Source `legacy_migration`; junk is refused by the rules. |
| Amazon | The Amazon refresh (`Services::Books::AmazonProductService`) | The book's cover comes from the best physical edition with an image; with none, the first edition with one in binding order (ebook, then audiobook; `Rules::BINDING_ORDER`). Each edition's own cover is attached too (`amazon_edition`). Details of the refresh: `docs/features/amazon-creators-api.md`. |
| Goodreads step | A new book's enrichment workflow, after the step matches a page (`Workflows::Books::Steps::Goodreads`) | Attaches the matched page's `cover_url`. A cover that cannot be had never changes the step's outcome; a failure is logged. See `docs/features/enrichment-workflows.md`. |
| The sweep | Books that still have no usable cover, below | Edition images, then the Goodreads page's cover. |
| Agent queue | Books the sweep left without a usable cover | An agent finds an image URL on the web. |
| Admin tool | One book a person asked about | `set_book_cover`, protected. |
| Admin image form | `Admin::ImagesController` | Making an image primary on a book or edition stamps `source: admin`. Only a change to `primary` stamps it, so editing the notes of an automatic cover does not protect it. |

Goodreads pages keep their cover URL (`cover_url`, parser version 3).
`books:covers:reparse_goodreads_pages` fills it for pages stored before that, without fetching.

## The sweep

A background pass that finds covers for books that have none, or only a small one. On in
production unless `BOOKS_COVER_SWEEP_ENABLED` is `0` or `false` (off elsewhere unless it is `1` or `true`).
`bin/rails "books:covers:sweep[pause]"` and `[resume]` stop and start it without a deploy
(`Services::Books::Covers::Sweep::Switch`, a Redis flag). Off or paused, queued jobs clear their marks and exit.

**Candidates** (`Services::Books::Covers::Sweep::Candidates`): not provisional, titled, with
`amazon_enriched_at` set (Amazon has been asked), no usable cover (`Rules.needs_cover_sql`), and either
ranked in the default primary books ranking or listed by at least `sweep_min_user_list_users` (1) readers.
Order: ranked first by rank, then unranked by `user_list_users_count` descending, then id.

**Once per book.** A book with a `sweep` ledger row is not a candidate again until something it could
use is newer than that row: a new edition image, its Goodreads page updated, or a new Goodreads id
identifier. A row whose reason is `download_failed` is retried after 7 days.
`books:covers:resweep` deletes sweep rows by hand.

**Per book** (`Sweep::RunBook`, ending in exactly one `sweep` ledger row):

1. Walk the book's own edition images (`Services::Books::Covers::EditionCover`): binding order,
   hardcover first, best-selling first within a binding (lowest Amazon sales rank, `popularity`; unranked editions last), for as long as the cover is absent or still
   upgradeable. A 120px hardcover image does not stop the walk before a 400px paperback one.
2. A cover that is no longer upgradeable ends the run (`existing_cover_kept`). A small cover goes on to
   Goodreads.
3. No numeric Goodreads id identifier: `no_goodreads_id`. A stored page read by an older parser is
   re-read first. A not-found page, or a found one with no cover: `goodreads_no_cover`.
4. No usable stored page: the book needs a fetch (below), then the run is repeated with the answer. A
   fetch that yields no cover also ends `goodreads_no_cover`.
5. The page check (`GoodreadsEnrichment::PageCheck`) runs before the page's cover is used. A failure
   ends `page_check_failed`. A page that fails on its title and on nothing else is a `title_lead`: the
   row carries the page as a lead for an agent.
6. `Attach` with source `goodreads`. A refusal is `all_refused`; a failed download is
   `nothing_to_apply` with reason `download_failed` (not a failure), retried after 7 days. If an edition
   cover was applied earlier in the run, the row stays `applied` (reason `edition`, or `download_failed`
   so the retry still fires).

Outcomes are only `applied` and `nothing_to_apply`. The row's `facts` hold the attempts.

**Pacing.** Three jobs, on the `book_covers` and `goodreads_fetch` queues:

- `Books::Covers::SweepSchedulerJob` runs every minute (`config/schedule.yml`) and is the only pump.
  A short Redis lock (`Sweep::SchedulerLock`, 50 s) keeps two runs from overlapping, and a pop removes
  each parked entry with its own `HDEL` and keeps only the ones it won, so no book is handed out twice.
  It refreshes the in-flight mark of every parked book, pops parked books oldest first into
  `SweepFetchJob` while fetch slots and budget are free and the Goodreads gate is not refusing
  ordinary turns (a block, or the daily cap reached: it pops nothing until the gate reopens), and tops `book_covers` up with
  `sweep_batch_size` (50) candidates when the queue is below `sweep_low_water` (10) and fewer than
  `sweep_max_parked` (50) books are parked.
- `SweepBookJob` (queue `book_covers`) runs `RunBook`. A book that needs a fetch is **parked**, with the
  edition walk's result, not scheduled; nothing polls.
- `SweepFetchJob` (queue `goodreads_fetch`) takes a turn in the shared Goodreads gate and fetches the
  page, nothing else: no image is downloaded on that capsule, so a slow image host cannot hold the
  single Goodreads slot that imports and readers share. A refused turn parks the book (it is
  never scheduled for the reopen time), so a long block costs nothing and nothing wakes together. A page that answered goes back to
  `SweepBookJob` with `fetched: true`. No answer (fetcher down, Goodreads unavailable) is tried an hour
  later, up to `sweep_fetch_attempts` (3), then the marks are cleared with no row and the book is picked
  again later.
- `book_covers` has its own Sidekiq capsule with concurrency 1 (`config/initializers/sidekiq.rb`), so
  the downloads never take threads from members' jobs.

**The Goodreads budget.** The sweep may take `sweep_daily_goodreads_fetches` (1000 per UTC day) gate
turns, counted when the gate grants a turn (a wait or a fetch), not when the page arrives. At most
`sweep_max_waiting_fetches` (3) sweep books hold a reservation in the gate's line at once
(`Sweep::Fetching`), so imports keep their turns while the sweep runs. A book that finds the slots full
or the budget spent is parked.

**In-flight marks** (`Sweep::InFlight`, Redis, TTL `in_flight_ttl`, 1 day) stop the scheduler handing out
a book already queued, scheduled or parked. Every reschedule and every scheduler tick re-marks them. The
parked set, the reservations and the day's budget are Redis hashes too.

## The agent queue

The `books.cover` type of the enrichment queue (`Services::Books::QueueTypes::Cover`; the queue's
machinery is in `docs/features/enrichment-queue.md`).

- **Candidates**: books with no usable cover that the sweep tried (a `sweep` row exists). Scope `ranked`
  or `all` as for every type.
- **Priority** (lower first): books with no cover at all before those with an upgradeable one, then rank
  (unranked by readers listing them), and within a tie a book with a title-only Goodreads lead first.
- **Payload**: title, subtitle, authors, first published year, original language, countries, the book's
  and its editions' identifiers, the book's URL, the Goodreads page's facts (its `cover_url` withheld,
  with the failed check named, when the sweep rejected the page: that page describes another book), the
  sweep's reason and attempts, and the lead.
- **Answer**: either `image_url` plus `source_page_url`, or `duplicate_of_book_id`, never both.
- **Apply**: an image goes through `Attach` (source `agent`, `source_page_url` in metadata) and writes an
  `agent` ledger row; a refused or failed image fails the item with the reason. A duplicate is flagged
  as a `DuplicateCandidate` (source Agent, shown on the duplicates page) with a row of reason
  `duplicate`. A book that gained a usable cover meanwhile is no longer needed.
- **Prompt**: `config/mcp/books/prompts/enrichment/cover.md.erb`, behind the admin page's Copy prompt
  button on "Book cover".

## The admin tool

`set_book_cover`: `POST /api/v1/admin/books/:id/cover` with `{image_url, source_page_url?}`, scope
`books:admin:write`; the token's owner must be allowed to update the book
(`Api::V1::Admin::Books::BookCoversController`). It calls `Attach` with `override: true`, so it replaces
any cover and keeps the old image non-primary. The result is stored with source `admin_mcp` and is
never replaced automatically. 201 when applied (with `replaced_image_id`); 200 with the existing image
when the same URL is already the cover (no ledger row; if that cover came from an automatic source its source is changed to `admin_mcp`, so it is protected too); 422 with the reason when refused or failed; 400
for unknown fields or non-http(s) URLs. Every attempt that reaches the download writes a `books.cover`
ledger row with provider `admin_mcp`. For bulk work use the queue.

## What readers see

The book page cover (`Books::CoverComponent`) shows a cover 200px wide or more across the sidebar as
before. A narrower one is shown at its own width, never stretched (`max-width: min(<width>px, 100%)`),
centred in the same grey 2:3 box as the placeholder. A cover with no recorded width renders full; no
cover renders the placeholder.

## User-list counts

`books_books.user_list_users_count` is the number of distinct users with the book on any list,
refreshed daily at 03:45 by `Books::UserListCountsJob` (`Services::Books::UserListCounts`). The sweep, the
cover queue and the Amazon refresh all use it to order unranked books.

## Config

| Name | Where | Default |
|---|---|---|
| `BOOKS_COVER_SWEEP_ENABLED` | ENV, read in `config/initializers/book_covers.rb` | off |
| `BOOKS_COVER_SWEEP_GOODREADS_DAILY` | ENV | 1000 |
| `sweep_batch_size`, `sweep_low_water` | `config.x.book_covers` | 50, 10 |
| `sweep_min_user_list_users` | same | 1 |
| `sweep_max_waiting_fetches` | same | 3 |
| `sweep_max_parked` | same | 50 |
| `sweep_fetch_attempts` | same | 3 |
| `in_flight_ttl` | same | 1 day |

The rule constants (80, 200, 0.5 to 3.0, 10 MB) are in `Services::Books::Covers::Rules`.

## Rake tasks

All in `lib/tasks/books/covers.rake`. Where a task takes `dry_run` or `apply`, apply queues a job on `low`.

| Task | Does |
|---|---|
| `books:covers:sweep_status` | Read-only: sweep on or off, today's Goodreads budget used and remaining, the gate state, fetching slots, the parked count and its 5 oldest, the in-flight count and the `book_covers` queue size. A Goodreads block pauses the sweep by design: the scheduler pops nothing until the gate reopens. |
| `books:covers:remove_junk[dry_run\|apply,reason]` | Destroys book and edition images (never music or games) that fail the size rules. The dry run prints counts by parent type and by size per type. The optional `reason` is `too_small` (the placeholders) or `bad_shape` (wide or tall images, which may be real covers), so the two can be decided separately. Images with no recorded size are counted and left alone. The worker logs the counts. |
| `books:covers:promote_edition_covers[dry_run\|apply]` | Copies the best edition image onto books with no usable cover; self-continuing, 500 books at a time. |
| `books:covers:reparse_goodreads_pages` | Reads `cover_url` from stored found pages; fetches nothing. |
| `books:covers:resweep[ids\|all]` | Deletes the sweep's ledger rows (ids space-separated) so the sweep tries those books again. |

Launch order (`docs/launch-todo.md` section 4): step 30 remove junk, 31 promote edition covers (after
30's job has finished), 32 reparse stored pages, 33 turn the sweep on, 34 fill the agent queue
(`enrichment_queue:fill[books.cover,ranked]`) once the ranked tier of the sweep has finished.

## Known gaps

- An edition cover that fails on a storage read error during the walk is not recorded as
  `download_failed`; a permanently dead URL is retried weekly forever.
- Edition attempts in the ledger facts carry no `source` key.
- Images stored without a recorded width are never judged or upgraded; `remove_junk` leaves them alone.
