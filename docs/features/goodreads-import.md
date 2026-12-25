# Goodreads import

Members will upload their Goodreads library export and get their shelves, dates, ratings and
reviews on the books site. The legacy app had this feature and it produced most of the legacy
catalog's bad data; this one is built so that it cannot. Spec:
`docs/superpowers/specs/2026-10-03-goodreads-import-design.md`.

## Status

| Increment | What | State |
|---|---|---|
| 1 | Optional review ratings | shipped |
| 2 | Provisional books and authors (`docs/features/books-provisional-records.md`) | shipped |
| 3 | Resolver core: parsing, tables, edition resolution, dry run | shipped |
| 4 | Goodreads page fetcher and verification | shipped |
| 5 | Legacy replay | shipped |
| 6 | Member upload, library write, approval (automatic) | shipped |
| 7 | Finishing failed legacy imports | this doc |
| 8 | Imports wait for Goodreads instead of creating unconfirmed books; turns in the line, the stop rule, retries, five-minute runs | shipped |

Members import at `/my/goodreads-import` ("Member import" below). The dry-run rake and the legacy replay's rakes are
the other entry points.

## Parsing

`Books::Goodreads::ExportFile.parse(bytes)` decodes the file, parses it with liberal quoting, and
refuses it unless the `Book Id`, `Title`, `Author` and `Exclusive Shelf` headers are present. It
never refuses a row.

- Decoding: the BOM is stripped. A file that is UTF-8 apart from stray bytes stays UTF-8, with the
  stray bytes scrubbed. Anything else is read as Windows-1252, its undefined bytes dropped. NUL
  bytes are removed.
- A row whose field count differs from the header's (a stray quote split a field) is failed with
  "columns do not line up with the header". Nothing in it is read or stored, not even `raw`,
  because any value, Private Notes included, may sit under the wrong header.

`Books::Goodreads::ExportRow` reads one row by header name:

- The Goodreads id is the leading digits of whatever form it arrives in (`Books::GoodreadsId`).
- ISBNs are checksum-validated and converted both ways (`Books::Isbn`, the Rails twin of
  `data-sources/src/common/normalize.py`). An invalid ISBN is dropped.
- The title is kept whole. Only a trailing `(Series Name, #N)` is split off into
  `series_name`/`series_number`.
- Only the primary `Author` is an author. `Additional Authors` is passed to the matching AI as
  context, because Goodreads mixes translators and illustrators into it.
- `My Rating` is read as a decimal. Goodreads exports quarter stars since 2026-10-05, so `4.0` and `3.75` both parse;
  0 means unrated. An unreadable value is dropped.
- A value that does not parse is dropped and recorded in the row's `notes`.
- `Private Notes` is never stored.

## Book page parser v2 and enrichment

`Books::Goodreads::BookPage` is at version 2. Beyond the identity facts the import reads, it reads the
description, genres, page count, format and the id of the work's main edition (`best_book_id`), and each
series with its Goodreads series id. Ratings are still never read. The HTML is kept, so a version bump is
re-read from the cache (`GoodreadsPages::Reparse`) with no fetch; a page at an older version is re-read
before the enrichment step uses it.

The `goodreads` step of `books.book_enrichment` (see [Enrichment workflows](./enrichment-workflows.md))
reuses this machinery for new books:

- **One gate turn for every fetch.** The import's `FetchPageJob` and the enrichment step both take a turn
  through `Books::Goodreads::GateTurn`, so the 15 s spacing, the 3,000-per-UTC-day cap and the 6 h block
  cooldown are one budget. The one exception is the priority lane for a reader adding a book
  (below). Books a user's import creates usually cost the
  enrichment step no fetch, because they arrive with a Goodreads id and a cached page.
- **The search cache.** `books_goodreads_searches` stores each title search (rows and HTML, `found` or
  `no_results`) keyed by the normalized query and is fresh for 30 days, so a retried or repeated search
  fetches nothing. `Books::Goodreads::SearchPage` (version 2) reads the card layout Goodreads moved to
  in November 2026 and falls back to the older table layout. Card ratings counts are abbreviated
  ("12k ratings") and read as round numbers; they only order the candidates.
- **A match is durable.** It is the `books_work_goodreads_id` identifier with source `goodreads`, which is
  separate from the `goodreads_import` source of user-import data.

## Data model

- `books_goodreads_imports`: one per upload. A partial unique index allows one import in progress
  per user.
- `books_goodreads_editions`: the unit that is resolved, keyed by Goodreads id plus signature
  (digest of the normalized, series-stripped title and primary author). An edition is shared by
  every import that names it. A row claiming a real id under another title gets its own edition.
  `book_id` is nullified if the book is deleted; the book merger moves editions. Goodreads'
  "Binding" is stored as `book_format` (`binding` collides with `Kernel#binding`).
- `books_goodreads_import_rows`: one per CSV row, with the user's fields, `notes`, and later the
  ids it wrote.
- `books_goodreads_import_records`: provenance. Every book, author, book_author and identifier an
  import created.

Editions reference `books_books`, so truncating books for a migration pass empties them too. That
is intended: the replay rebuilds them.

## Resolution

`Services::Books::GoodreadsImports::ResolveImport` resolves each distinct edition once, through
`ResolveEdition`:

1. **Cache.** An edition already resolved to a book that exists is reused.
2. **Finder.** The full books finder (identifiers, exact, OpenSearch, Open Library, AI), with the
   edition as the match decision's subject. The finder does not filter provisional books, so a
   later import links to an earlier import's provisional book instead of making another.
3. **Outcome.** A match links. The finder flags medium, low and fallback decisions. No match
   goes to Goodreads verification (below). An AI "none of these" goes there too; it is flagged only when the finder flagged it (medium or low confidence, or a confident answer with a source down, which the finder records as medium). A confident "none of these" is not flagged. Nothing falls back to the top search hit. A failed AI call (the finder's `fallback`
   decision) is not an answer: the edition is left unresolved for the next run, so an AI outage
   cannot fill the catalog with duplicates. A decision that does not end up as the edition's
   (the run failed, or another import resolved the edition first) is taken out of the review
   queue.

`CreateBook` holds `pg_advisory_xact_lock` on the edition's signature, re-reads the edition, adopts
a book that a same-signature edition created since the finder looked (never one the finder already
considered), and otherwise creates through `DataImporters::Books::Book::Importer` with:

- `title:` the page's or the edition's title, without its closing series or format note unless the author
  already has a book under what is left (`BookTitle`). It is never split into title and subtitle: the part before
  the colon alone would match the author's other books by rule. Whatever is stored, the same export title under
  another Goodreads id has to match it by rule (`CreateBookTest`);
- `match:` the finder's match, so the finder and the AI run once;
- `provisional: true`, for the book and any author it creates;
- `stamp_identifiers: true`, so the edition's Goodreads id and ISBNs are on the book even when Open
  Library is down. With a Goodreads page the ISBNs are the page's alone, never the file's: a file can pair a real
  book with another book's ISBN;
- `enrich: false`, because enrichment runs on approval, automatic for member imports ("Member import" below).

A book that comes out of the importer with no author is rolled back (`CreateFailed`) and the
edition retried later: an authorless book cannot be found by any later author-aware search.

Counters (`matched`, `created`, `flagged`, `parked`) are recomputed from state after each run, so a
retry is safe. `ai_calls_count` counts calls as they happen. Matching AI is not capped. A failing
edition records its error on its rows and stays unresolved for the next run; Postgres errors
re-raise.

## Goodreads verification

An edition the finder cannot match is checked against its Goodreads page before a book is made
for it. Matched editions never touch Goodreads.

**A member import never creates a book Goodreads has not confirmed.** A file alone is no proof
that a book exists: an invented export once polluted the catalogue. With no page, the edition
waits and nothing is created. The books of an older import that were created unverified are
the one exception ("Books created unverified", below).

- **Cache.** `books_goodreads_pages` holds one row per Goodreads id. A `found` or `not_found` page
  is the answer for good. A `blocked` or `unparseable` page keeps its HTML for a later look and is
  fetched again. HTML is gzipped on the private `private_imports` storage service
  (`PRIVATE_IMPORTS_STORAGE_*`, `deployment/ENV.md`) and never served; nothing generates a URL
  for it.
- **Waiting.** With a conclusive page cached, `SettleEdition` decides at once. Otherwise the edition waits
  (`verification: pending`, with the waiting import in `pending_import_id`) and the import's rows
  that name it wait with it. The edition asks Goodreads for nothing itself: the import takes turns in
  the line (below), and `Books::Goodreads::FetchPageJob` is queued for each turn it takes. A match
  that ends a wait (another import's run loaded the edition before it was sent to wait, and the finder then
  matched it) takes the edition's lock like the wait does and clears every mark of it, and the imports that
  waited are woken. A row whose edition has a book is never "awaiting Goodreads", whatever the edition's
  verification still says: it needs no page, so its import writes it.
- **Fetching.** `FetchPageJob` runs on the `goodreads_fetch` capsule, one at a time, through
  `PageFetcher::Client` with `wait_for_selector: "h1"`. `Books::Goodreads::FetchGate` (Redis)
  hands out start times at least `fetch_interval` apart (15 s) and caps a UTC day at
  `daily_fetch_cap` (3,000), each fetch counted against the day it starts on, so a line that runs
  past midnight fills the next day's cap. A job waits for its turn by rescheduling itself, and a turn that came
  due late (after a deploy or a slow fetch) still waits out `fetch_interval` since the last fetch
  actually began. A page with no title or no contributors is unparseable, never found. A 401/403/429, any
  other status it cannot read, or a page whose `<title>` is not Goodreads' (a challenge) blocks all
  fetching for `block_cooldown` (6 h). A Goodreads page it cannot read does not block; it counts as
  no answer. Goodreads' own 503 page and timeouts are retried through the line up to
  `fetch_attempts` (3), each retry going to the back of the line with its wait starting again, and then count as no answer too. Settings: `config/initializers/goodreads.rb`.
- **The priority lane (user-added books).** Ordinary turns use `daily_fetch_cap - priority_reserved`
  (2,900 of 3,000 by default). A reader adding a book has its own slice, `priority_reserved`
  (`GOODREADS_PRIORITY_RESERVED`, default 100) a day, and falls back to the ordinary line when the slice is
  spent. Actual starts are capped per UTC day as well as reservations, and ordinary turns are held back by the
  part of the slice priority has not used. A priority turn is protected for 90 seconds (ordinary turns step
  aside while it is due) and is re-armed while spacing makes it wait. A cap of 0 stops fetching.
  `StatusReport` and `FixesReport` print ordinary use only, against the full cap. The priority jobs run on
  `goodreads_fetch_priority`, in the same one-thread capsule as `goodreads_fetch`.
  See `docs/features/user-added-books.md`.
- **Reading.** `Books::Goodreads::BookPage` reads `__NEXT_DATA__`, or the markup and `ld+json`
  when a page has none (1 page in 20, measured). It reads title, series, contributors with roles,
  original year, ISBNs and ASIN, and never descriptions. An unknown id is a 200 titled "Page not
  found".
- **Agreement** (`Books::Goodreads::Agreement`), always against a page we fetched, never a legacy one
  ("Legacy seed"):
  - Main titles must match. A main title is normalized, with no series suffix, no subtitle and no
    punctuation.
  - The edition's primary author must be one of these, as a fuller or shorter form of the same
    name:
    - the page's primary contributor;
    - an Author or Writer;
    - a contributor with no role.
- **Outcomes.** What `SettleEdition`, `NoUsableAnswer` and `FetchPageJob` do with each answer:

  | Goodreads gave | What happens |
  |---|---|
  | A page that agrees | A provisional book with the page's title and its Author and Writer contributors (never translators, illustrators or editors), verified. Series are not linked, because `Books::Series` has no provisional flag. The page row keeps every series it names, with Goodreads' series id, for a later series backfill. |
  | A page that says the id does not exist, or names another book | The edition is parked, with its waiting rows, which read "not found on Goodreads" or "does not match its Goodreads page". Nothing is created. The edition is shared, so Goodreads' no is the answer for every import that names it, now and later. |
  | No usable answer: Goodreads' 503 page, a timeout or an error about this one page from the fetcher (a browser error, a navigation timeout, an upstream failure) on every try, a page that cannot be read, or settling that raised | One failed day for each pending row of a member import waiting on the edition (a legacy replay import never waits for a page). A row on its third (`lookup_failure_limit`) is set aside as `unchecked` ("could not be checked with Goodreads"), for that import only: the edition keeps waiting while another import still has a pending row on it. The edition leaves the line and is asked for again after 24 hours. |
  | No answer possible: a block, a challenge page, the day's cap spent, or our fetcher being down (its breaker open, a client that is not configured, a request the fetcher refuses (4xx), a refused or dropped connection, a 5xx with no page-failure code, or an answer that is no 2xx, 4xx or 5xx, such as the 302 to its login when its access token has expired) | Nothing is counted, however long it lasts. The editions leave the line until the gate reopens (10 minutes when it does not say, an hour for the fetcher), and the sweep asks again. |
  | A fetch job that was lost (a crash, a Redis flush) | An edition waiting longer than a day, a full day's fetch line (`daily_fetch_cap` × `fetch_interval`, 3,000 × 15 s = 12.5 h) and an hour (37.5 h) counts one failed try, leaves the line and is asked for again at once. A line filled at noon runs past midnight into the next day's cap, so a legitimate wait can pass 24 hours; a retry after a 503 starts the wait again. |
  | Lookups stopped for the import (the stop rule, below) | Its rows still waiting are set aside as `unchecked` ("lookups stopped: too few of this file's books are on Goodreads"). |

  Only `unchecked` rows are given up on, and only for the import that gave up: `unchecked` is
  not a verdict on the book, and an edition is parked only by Goodreads' own answer. Rerun, which puts
  `unchecked` rows back to pending, is offered only for a failed, stuck or stopped import, so a completed import
  with some `unchecked` rows has none: its reader uploads again, which tries them afresh.
- **Turns in the line** (`RequestLookups`). One big upload must not fill the line ahead of every other
  member's, so an import has at most `lookups_in_line` (50) Goodreads ids in the line at once.
  - The unit is the Goodreads id. Editions of one id are one lookup, and an id any import already
    asked for counts toward this import's share without being asked for twice: the import's own
    editions of it are given the same request time, so the sweep's lost-page recovery reaches
    them whichever import asked first.
  - An id is skipped while any edition of it has a `lookup_after` in the future (a wait Goodreads
    set: a failed day, a block, the cap), so a new sibling neither jumps the wait nor clears it.
  - It asks after each edition of the import that starts waiting, after each page that settles or
    gives up (which frees a place, for every running import with a row on that id) and in the
    recovery sweep, so calling it again is harmless. Its callers run the stop rule first: a run after each
    edition that starts waiting, and a settled page, a given-up id and the sweep through
    `RequestLookups.stop_then_ask`.
  - It asks for nothing while the import is finished, rejected or stopped, or while the gate is
    blocked or the day's cap is spent. The editions stay unasked and are picked up once the gate
    reopens.
- **The stop rule** (`StopLookups`). An invented export costs a lookup for every book, and every one
  ends the same way, so the import stops asking once it is clear Goodreads does not know its file.
  Over the import's distinct editions, an answer is a page that settled an edition: a miss (parked) or a
  book Goodreads confirmed. Matched editions are books we already hold; they say nothing about
  Goodreads but count against a stop, since a real library with some dead pages has more matches than
  misses. The import stops when:
  - it has at least `stop_after_answers` (25) answers, and
  - at least `stop_miss_share` (0.8) of them are misses, and it has more misses than matches, and
  - it has tried at least `stop_after_tried` (200) of its books (matched, settled, waiting on
    Goodreads, or named only by rows already set aside), or has none left untried. The 200 is there because matches are only counted as the run
    resolves the file: dead pages early in a real library stopped it before its matches were counted.

  Stopping sets `lookups: stopped` and sets aside every row still waiting on Goodreads, so the
  import has nothing left to wait for on Goodreads and completes with what it has. It runs after every edition that
  starts waiting and every settled page, under the import's lock, from a fresh read. Only an import
  in progress and not rejected is judged. Rows waiting for a match retry are not set aside, so they still
  hold a stopped import until their retries are spent. A **Rerun** of a stopped import (complete or not) sets
  `lookups: forced`, which is never stopped again: every book is looked up. Rerun is offered only for a failed,
  stuck or stopped import, and only a stopped one is forced.
- **Retries.** An unreadable file fails the import at once. No other failure does at the first try.
  - A book whose match failed (an AI outage, an error in the finder) keeps its row pending, with the
    error, and is tried again after 10 minutes, 2 hours and 22 hours (`match_retry_delays`). A fourth
    failure sets the row aside as `unchecked` ("could not be matched"). The run that follows is queued
    for the earliest retry, and the import waits in `verifying`.
  - A run that failed is tried again after 10 minutes, 1 hour and 6 hours (`run_retry_delays`). The
    fourth failure in a row fails the import and emails the admin, with the number of runs that
    failed. A run that ends normally forgets its failures.
  - A run that went quiet counts as a failed run (the recovery sweep, below), and a lost page counts as
    a failed try (the Outcomes table).
- **Books created unverified.** Before this, an edition with no page was settled by creating its book
  unverified (`verification: unverified`) for a later check. No member import does this any more.
  What exists is older. `bin/rails "books:goodreads:verify_unverified[limit]"`
  (`VerifyUnverifiedJob`) queues a check for every provisional book created unverified, and for
  editions waiting longer than a day plus the day's fetch line plus an hour; an id whose page is cached is settled
  without a fetch. A page for the same Goodreads id settling for any import rechecks them as well
  (`SettleEditionsJob`). `SettleEdition` then only sets the edition's verification from the page and leaves
  the book alone: a later `not_found` or `mismatch` is recorded on the edition and shown on the import's
  admin page (Created tab, verification column). An edition whose created book was since deleted is
  left alone: the next resolution sends it back to the finder. The recovery sweep does not re-check
  these books, because that spends fetches. Auto-approval does not publish them (below).

An import waiting on pages sits in `verifying` until they settle ("Member import" below).

## Member import

Spec §7, §10, §11. A signed-in user (any account, not only paying members) uploads their export at
`/my/goodreads-import`, linked from the account menu (and the drawer's My Books section).

**Upload.** `ValidateUpload` refuses, before any import row exists:
- a missing file, or one over 10 MB;
- anything that is not a Goodreads export with rows (an xlsx renamed `.csv` included);
- a file in which no row is usable, such as one converted from another app with an empty Book Id column;
- an upload while the user has an import in progress (also a database index);
- a fourth member import in 24 hours.

Settings are in `config/initializers/goodreads_imports.rb`. `StartImport` stores the file on `private_imports`, the
file's row count (`total_rows`) and whether the member wants an email (`email_when_done`), and queues
`Books::Goodreads::RunImportJob`.

**The pages.** The member never sees a status word or a counter of matches, and is never asked to check a match.
- **Upload** (`/my/goodreads-import`): how to export, the file, the email box (left out for an account with no
  address) and earlier imports, each as Importing, Finished, Stopped or Removed (`GoodreadsImport#reader_status`).
- **Importing** (`/my/goodreads-import/:id` while it runs): a progress bar, the 12 books saved last and the email box.
  `books--goodreads-import-progress` asks `/progress` every 5 seconds while the tab is visible and writes the answer
  into the page; new covers come along only when there are any. It stops when the member is signed out or the import is
  gone. `ImportProgress` counts rows of the file, not books: the row count is known at the upload and every row ends
  with an answer, so the bar always reaches 100%. When only Goodreads' pages are missing, the text says how many.
- **Finished** (same address): the page turns into it by itself. `ImportSummary` works it out from the import's rows,
  so older imports have it too. A book counts once, also when it was on the member's lists already. Ratings and reviews
  are the file's. Lists are the ones its shelves lead to; `shelf_lists` says which of them the import made. Deleting a
  book later changes none of this, and a deleted list is left out. Rows nothing came of are listed with a plain reason
  (first 100). The books are in the file's order, 100 a page.
- A failed import says it stopped and shows the same summary of what it did add. A rejected one says only that an admin
  removed the books.

**The member's email** (`GoodreadsImportMailer`, sent by `EmailReader`): one per import, when it completes or fails for
good, if the box is ticked. `emailed_at` is set first, so a rerun never sends a second. Imports made by
`FinishLegacyImports` never send one. An error here touches neither the import nor the admin's email.

**The run** (`Services::Books::GoodreadsImports::RunImport`) goes parse → resolve → verify → write → complete.
- Every phase can run again. The run claims the import with a conditional `UPDATE` from `queued` or `verifying`, so
  however many triggers ask for a run, only one does it.
- **Five-minute runs.** A run works for `run_slice` (5 minutes), checked after each edition, so every run resolves at
  least one. If editions are left it hands the import back: `resolving` becomes `queued` with a `retry_at` of now, and
  the next run is queued. The queue's order lets other members' imports go first, so a 10,000-book export does not
  hold a worker for days. If the push is lost, the sweep finds the import by its `retry_at`. A hand-back is not a
  failure and clears the failure count.
- **`run_number`.** Each import holds a number. A job carries the number the import had when it was pushed
  (`RunImportJob.push`), and a claim needs the import still to have it and adds one; every later change of the
  import's status a run makes is conditional on the new number and the phase. So of several jobs for one import (the sweep queues another while the
  first waits in a busy queue, a deploy pushes an old job back) one claims. Taking an import from a run (Rerun, or
  the sweep recovering a quiet run) adds one more, so that run, if it wakes, cannot move the import on, queue a run or
  send the email. It may still finish the edition it was on (link or create a Goodreads-confirmed book, count a failed
  match, rewrite the counters, ask for lookups), which is safe to repeat. This is why an import has one live run, and why a stale job cannot write over a rerun, a
  reject or the retry that replaced it. A spare job also claims nothing from a queued import before its `retry_at`,
  so it cannot use up the retries early.
- An import with books waiting on Goodreads, or on a scheduled match retry, stops in `verifying`. `SettleEditionsJob`
  resumes it once nothing it names is pending, and a match retry queues a run for its time.
- **A deploy mid-run.** Sidekiq pushes a running job back onto the queue when it stops, but the pushed-back job
  carries the old number and cannot claim. So `RunImportJob` rescues `Sidekiq::Shutdown`, hands the import
  back as `queued` with a due `retry_at` (only if this run still holds it), pushes a job with the number the run
  held and re-raises. A job pushed during the deploy overlap can be dropped by an old worker; the sweep queues it again.
- **What "stuck" means.** An import in progress that has made no progress for `stuck_after` (2 hours): `updated_at` is
  that old. One in `verifying` with a row waiting on Goodreads or on a match retry, or whose `retry_at` is in the
  future, is waiting as designed, however quiet, and is not stuck. The admin page offers Rerun for a stuck import.
- **The recovery sweep** (`Books::Goodreads::RecoverImportsJob`, every 10 minutes, `RecoverImports`), for member
  imports only, in this order. A run touches its import after each edition it resolves, after each batch it saves, and every 250 rows it parses.
  1. A run in `parsing`, `resolving` or `writing` untouched for `recover_after` (90 minutes: one edition can wait about
     30 on a hung AI call, and can make two in a row) is a failed run: it goes through `RunFailure` like any other, takes the import from
     that run (`run_number` + 1) and queues the next after the usual delay. Rejected imports are left alone.
  2. Editions a running import's pending row waits on, past the longest wait for a page (a day, a full line and an hour), count one failed try and
     leave the line (a lost fetch job). An import that was rejected or stopped no longer waits.
  3. A run is queued for a `verifying` import with a match retry that is due, and for a `queued` import whose
     `retry_at` has passed or, with none, that nothing has touched for 10 minutes: a scheduled run whose job was
     lost. Every sweep queues another until one claims.
  4. The stop rule runs for each running import, then its next lookups are asked for (`RequestLookups`): editions
     left unasked because the gate was closed or a shutdown came between resolving an edition and judging the file.
     A stopped import has its waiting rows set aside here.
  5. Each `verifying` import with a settled book nobody saved has it saved to the lists (`SaveSettled`), for a settle
     job whose save failed. No heartbeat, so a save here never hides a dead run.
  6. `verifying` imports that wait on nothing are resumed (`RunImport.resume_waiting`), for a wake-up that was lost.
     This comes after steps 4 and 5, so an import whose last waiting row was just set aside resumes in the same sweep,
     and a finished import finds its books saved.
  7. For 24 hours after a rejection, what the import created that is still provisional and unused is deleted
     again (`DeleteCreated`), as `Revert` does.

  One import's error is logged and does not stop the others. A Postgres error re-raises and stops the sweep, which
  the next one repeats, except in the save step, where only an error another try can cure does. The sweep does not re-check provisional books created unverified: `books:goodreads:verify_unverified` still does that, on request, because it spends Goodreads fetches.
- A failure with no retry left (or an unreadable file) fails the import with its error. The admin page's Rerun puts the unwritten
  failed rows and the `unchecked` rows back to pending and runs it again.
- Each member import, complete or failed for good, sends `AdminMailer#goodreads_import_finished` to `notify_to`
  (contact@thegreatestbooks.org), with the counts, how many rows are `unchecked`, whether lookups were stopped
  and, for a failed import, how many runs failed.

**Saving to the lists.** The library is saved in batches while the import runs, not once at the end, so a
member sees books land on their lists within seconds. `SaveSettled` loops `WriteLibrary` (one batch, up to
`save_books`, 100 books) until it takes none. `ResolveImport`, `RunImport`, `SettleEditionsJob` and the recovery sweep
call it. Books are saved:
- **Before the first edition** is resolved: a returning member's file may be matched already.
- **During resolving**, after an edition once `save_after_editions` (25) editions have been resolved or `save_after`
  (10 seconds) has passed since the last save.
- **At the end of each run**: when the loop ends, whether the import finished, handed itself back or was rejected
  (saving refuses a rejected import by itself).
- **When a page settles**: `SettleEditionsJob` saves the books that Goodreads confirmed, for every member import
  waiting on them, before it asks for the next lookups or resumes anything.
- **By the sweep**: a `verifying` import with a settled book nobody saved (the settle job's save failed, or another
  import's match ended its wait) is saved before it is resumed.

A run's own saves touch the import after each batch (the sweep reads `updated_at` as the run's sign of life). A settle
job's or the sweep's does not, so it cannot make a dead run look alive.

**WriteLibrary** takes the books that have a row not yet saved, lowest row number first, and writes only what their new
rows add, under the import's lock and then the user's row lock (the lock the list-item controller takes). It reads
every row of the import on each book, through the edition's current book, so two books merged between batches come
together. A run of batches ends as one save of the whole file would have left the library.
- Shelves:
  - `read`, `to-read` and `currently-reading` go to the default lists.
  - Every other shelf goes to a custom list, matched case-insensitively with hyphens read as spaces. A `favorites`
    shelf is a custom list, never the favorites list type. The list each shelf was given is kept on the import
    (`shelf_lists`).
  - A read book leaves the reading list the first time a read row arrives, and the same import never puts it back.
    Date Read is never replaced with today.
- Items are appended in shelf-position order, after what is already on the list, with `created_at` set to Date Added.
- One review per book is written: rated row first, then the latest read, then the lowest row number. Goodreads
  `<br/>` becomes newlines. Summaries are recalculated once per book after each batch (`WriteReviews`).
- The user's public goal pages are purged when a completion date changed.
- Each row's `applied` holds the list item ids and the review id it wrote, and the date it wrote on each item
  (`dates`). Revert ignores `dates`.
- A parked edition's rows are parked in the batch. A book whose rows wrote nothing is `skipped` ("already on your
  lists"). The same file twice writes nothing, and its rows come back `skipped`.

**A book that is already saved.** A later batch can meet a book the import saved earlier, or one the member changed.
What the member did wins:

| What is there | What the import does |
|---|---|
| An item the member removed | Not put back. |
| A custom list the member renamed | Found through `shelf_lists`, and it keeps receiving books. |
| A custom list the member deleted | Not made again. |
| An item with a blank `completed_on` the import filled, or one it wrote | A later row can change the date. |
| An item whose date the member changed | The date is left. The import owns a date only while the item still holds the one it wrote. |
| An item the member added themselves, with a blank date | The date is filled. |
| A review the import wrote and the member did not touch | Updated for a better row; deleted if the better row cannot make a valid review. |
| A review the member wrote, edited or deleted | Left as it is. |
| A reading item a read row replaces | Deleted. Nothing else is. |

**The final order.** `FinishLibrary` runs once, in `writing`, after the last save. Batches append in the order the
books settled, which is not shelf order, so it puts the items this import wrote in shelf order (`ShelfAsks`, the
same key `WriteLibrary` sorts one batch by). Only the positions those items already hold are handed out again, so
a book the member added meanwhile keeps its place. It also sets rows on editions nothing settled as `unchecked`, and
recalculates review averages for books whose review it recorded. If a row settled since the last save it changes
nothing and says so, and the run saves again (up to five rounds).

A list is left alone when the member rearranged it. `WriteLibrary` records each list's `manually_ordered` the first
time the import writes to it (`list_orders`). Where it was false then, the list was rearranged only if it is true now.
Moving an item sets the flag; removing a book and putting it back with Undo does not, because the item keeps its
place. Where the flag was already true, or nothing was recorded, the item ids decide: while nobody touched the list,
every item older than ours comes before all the others. A list the member had ordered by hand before the import is put in shelf order
too, if the ids show nobody touched it since. It is left alone only when the ids show it was rearranged since, or when a
book on it was removed and restored (the restored item has a new id). `list_orders` is cleared when the import is done.

**Lock order.** Every save takes the import's row lock (`FOR NO KEY UPDATE`), then the user's row lock, never a
book. `Revert` takes them in the same order. `FinishLibrary` does too. The saves and `FinishLibrary` never touch `updated_at`; `Revert` does.

**Bad data in one import.** Saving a batch can fail on the import's own data. `RunImport` takes the retries it always
had, and the import fails at the fourth failed run in a row. The settle job and the sweep log the error with the import's id and carry on
with the others, so one import's data never stops another. Only an error another try can cure re-raises there: a lost
connection, a cancelled or timed-out query, a lock wait that ran out, a deadlock or a serialization failure. The
file's own oddities no longer fail a save:
- a date outside the years 1000 to 9999 is dropped, with a note on the row;
- a shelf whose name is empty once hyphens become spaces (`-`) is ignored and gets no list;
- a shelf position of more than nine digits is dropped.

Accepted limit: a merge of two books that commits during a save is not guarded against, and it can leave that book
off the member's list.

**Admin: Books → Goodreads Imports.**
- The index filters by source (member by default), status and review status. It marks as stuck an import in progress
  that has made no progress for 2 hours (not one waiting for Goodreads or a scheduled retry), and has Approve selected.
- The show page lists the counts, the number of `unchecked` rows and, for a stopped import, that its lookups were
  stopped, then has four tabs:
  - Created: books and authors, with each edition's verification and its match decision;
  - Flagged decisions;
  - Parked rows;
  - Raw rows.
- Gates, as Repair Verdicts: approve, promote and rerun need write access; reject, delete and an approve that
  unticks records need delete access.
- **Automatic approval, confirmed books only.** When a member import finishes, `RunImport#finish` runs `Approve` with no
  reviewer, before it emails the admin, so an error in the email cannot skip it, and `confirmed_only: true`. It promotes the books whose Goodreads page was read and agreed (an edition with
  `verification: verified`), with their authors. An export is a text file that can name anything, so a book Goodreads
  has not confirmed is never created, and every book a member import now creates is confirmed. One created unverified
  by an older import stays provisional, and that import stays pending here until an admin approves or rejects it.
  `config.x.goodreads_imports.auto_approve` (`config/initializers/goodreads_imports.rb`,
  default true) switches it off. A failed approval is logged and leaves the import pending here, to approve by hand.
  The admin email still goes out. Replay imports are never auto-approved.
- **Approve** (`Approve`, `PromoteRecords`):
  - It deletes unticked records the import created, when nothing else uses them.
  - It promotes every provisional book the import created or its rows point at, with the book's provisional authors,
    then queues enrichment, including Amazon enrichment (`Books::AmazonProductEnrichmentJob`) for every promoted
    book, even one whose AI enrichment waits on its author. A book credited to a newly promoted author waits for that author's chain, as the importer
    does.
  - Promotion also purges the records' cached show pages (which carried `noindex` and the notice) and the public goal
    pages of the book's readers. It regenerates the users' favorites list when a promoted book is on anyone's
    favorites.
- **Reject** (`Revert`):
  - It deletes the list items and reviews in `applied`, plus the provisional books and authors the import created
    that no other import, list, review or curated list uses.
  - It removes stamped identifiers, recalculates summaries and purges goal pages.
  - It does not restore a reading item a read row replaced, or clear a date it filled.
  - It works at any moment, whatever the import is doing. One still running is failed as it is rejected (error
    "rejected while running"), which frees the member to upload again, ends its run as superseded and stops every claim on
    it (the sweep, a delayed job, a settle, Rerun). Its pending rows with no settled edition are set aside, and an edition
    that waited for its page goes to another member's running import that still waits on it, or is released
    (a legacy replay import never takes one). Giving up on an import's rows is a few statements whatever their number:
    the released editions and their flagged decisions are one update each, and the hand-overs one per import they go to.
  - It deletes only what is still provisional and nothing uses (`DeleteCreated`; `SKIP LOCKED`, so it never waits for
    a record in use). A lookup or a run that was creating a book at that moment can commit it after `Revert` looked,
    so the recovery sweep deletes again for 24 hours. Lookups, rows and counters stay as a record.
  - An approved import is rejected the same way, but its books are no longer provisional, so they stay.
  - A failed import may hold part of the member's library, and a later upload skips what it already saved, so do not
    reject a failed import just to tidy up. Its lists stay in the order the books were matched until it is rerun.
- Per record: promote, or delete while provisional (`DeleteProvisional`). It acts only on records the import created.
- Replay imports are listed but never approved, rejected or rerun here. A legacy import that failed or never
  finished is finished as a member import (below, "Finishing legacy imports"), and that one is approved here like an
  upload. Its page says which legacy import it finishes.

Provisional books show normally to their importer and are hidden from everyone else's view of the user's lists (spec
§9, `Books::UserList.catalog_items`).

E2E: `e2e/tests/books/account/goodreads-import.spec.ts` and `e2e/tests/books/admin/goodreads-imports.spec.ts`, with
`e2e:goodreads_import_seed` / `e2e:goodreads_import_cleanup`. `e2e:goodreads_import_running_seed` makes a running import no
worker touches, and `e2e:goodreads_import_step` moves it a row at a time (`[all]` finishes it).

### Legacy seed

    bin/rails books:goodreads:seed_legacy_pages

Loads the legacy app's scraped `goodreads_books` rows into the cache as found pages with
`source: legacy` and no HTML. There are about 12k page lookups and 27k search results; the
export-derived rows are skipped. The legacy writers merged translators, illustrators and an export
row's own author into one `authors` array, so every legacy name has no role. A cached id is never
overwritten, so the task can run again after each migration pass.

A legacy page is evidence, not an answer. Only a page we fetched from Goodreads
(`GoodreadsPage.authoritative`: `source: fetched`, found or not found) settles an edition or gives a
new book its title and authors, in an import and in a book added by its Goodreads link. With only a
legacy page the id goes through the fetch line like any other, and Goodreads' answer replaces the legacy
row, "not found" included. A fetch that is blocked or cannot be read leaves the row as it was. The
enrichment's `refresh: true` still fills a legacy row in place and keeps its title, authors and source.

## Legacy replay

**Paused since 2026-10-14; the Goodreads rebuild replaces it** (`docs/features/goodreads-rebuild.md`). Its
proposed relinks and identifier strips are retired there; `apply`, the loader and `repair_ratings` are reused.

Spec §12. The legacy app's 803 imports are replayed against the new resolver to measure it and to find the bad data
legacy left behind. Every finding is a `Books::RepairVerdict` (`books_repair_verdicts`, no foreign keys, keyed by
preserved ids): **never truncate that table**, the launch sequence relies on it. Nothing changes the catalog except
`books:goodreads_replay:apply`, which refuses to run while `config.x.goodreads_replay.auto_apply` is false. It has been
on since 2026-10-14, after the first production replay's hand check; `apply` acts on approved verdicts only.

A pass, after every books migration pass and in the launch sequence:

```bash
bin/rails books:goodreads:seed_legacy_pages  # once: legacy scraped pages into the page cache ("Legacy seed")
bin/rails books:goodreads_replay:load        # legacy imports, uploads (legacy R2, LEGACY_R2_*), rows
bin/rails books:goodreads_replay:fix_slugs   # 543 slug-form Goodreads ids -> strip_identifier (rule, approved)
bin/rails books:goodreads_replay:apply       # re-applies every approved verdict from earlier passes (gated)
bin/rails books:goodreads_replay:resolve     # queues pass one (low) and pass two (serial); re-run until both are 0
bin/rails books:goodreads_replay:duplicates  # one AI check per author name group, then the book-pair rule
bin/rails books:goodreads_replay:junk        # authorless books, books relinks leave unsupported
bin/rails books:goodreads_replay:apply
bin/rails books:goodreads_replay:repair_ratings  # restores quarter-star ratings legacy truncated; repeats every pass
bin/rails "books:goodreads_replay:report[../docs/data-quality/goodreads-replay.md]"
```

- **Load** is slow the first time: about 2.5 hours on development for ~388k rows, because rows are written one at a
  time. Each upload is downloaded once and kept on the private bucket. A blob the legacy bucket no longer holds fails
  that import only.
- **Resolve** runs the books finder in `verify: true`. Pass one uses the fast sources, with Open Library's identifier
  lookup in place of `/resolve`. Pass two adds `/resolve`, only for editions pass one disagreed on or could not match.
  Each replay row gets a `replay_finding` (agrees, duplicate, disagrees, unmatched, no legacy choice). Legacy's
  choice is the book holding the row's Goodreads id that is on that user's lists. Matches that agree with legacy warm
  the edition cache; a disagreement does not, because it is a relink an admin may reject.
  The replay never creates books and never fetches Goodreads pages; it only reads cached ones.
- **Relinks are all AI-decided.** Measured 2026-10-05: under `verify: true`, legacy's book always holds the row's
  Goodreads id, and that hit blocks the exact-match rule for any other book. So no rule ever decides a disagreement.
  Relinks are proposed, and the admin queue approves them in bulk. A relink also moves the row's identifiers when
  legacy's book contradicts the row on title and author.
- **Authors** are grouped by name with punctuation and spaces removed, and each group gets one `fast` AI call that
  clusters it into people (`Services::Ai::Tasks::Books::GroupSameAuthorsTask`). A merge is auto-approved only when the
  AI is highly confident and there is no year or external-identifier conflict.
- **Books** in a pending duplicate pair are auto-merged only with an equal title, identical authors and a shared
  identifier. Every other pair stays in the Duplicates queue.
- **Junk:** an authorless book is auto-flagged provisional unless it is on a curated list, in which case it is only
  proposed: curated list pages are not filtered. Flagging uses `update!`, so the book is reindexed, and apply queues a
  ranking recalculation for every configuration that ranked it, plus the default one, which cascades to authors.
- **Admin:** Books → Repair Verdicts filters by kind, status, decider and confidence, approves or rejects, and approves in
  bulk. Approval never applies; the next `apply` does. Rejecting an applied `mark_provisional` reverts it. Rejecting an
  applied merge or relink undoes nothing now, but stops it being applied again after the next books re-migration.
- **A relink copies instead of moving** when another of the user's replay rows still names legacy's book: the right book
  is added beside it, and the legacy book keeps the item and the review. Junk detection treats such a book as supported.
- **Apply batches the follow-ups.** Merges run with `defer_rankings: true`, and one run queues each ranking
  recalculation, the favorites rebuild and the author rankings once, not once per merge.
- **Auto-apply** was switched on (`config/initializers/goodreads_replay.rb`) on 2026-10-14, after 50 auto verdicts per
  kind were hand-checked with `books:goodreads_replay:sample[kind]`. Setting it back to false stops every later `apply`.

### Legacy truncation repair

The legacy app stored ratings as integers, so it truncated a Goodreads `3.75` to 3 on import. `books:goodreads_replay:repair_ratings`
(`RepairTruncatedRatings`, quarter-star spec §5.4) restores the CSV value on the review, but only for a review the creating
import provably wrote, because `stored == csv.floor` alone also matches a review that predates the upload (legacy used
`find_or_create_by`) or one the reader later set back to 3. `LoadImports` stamps each replay import's `started_at` and
`finished_at` from the legacy import's upload time and last status change. A legacy-origin review (id below
`RESERVED_CEILINGS["reviews"]`) is repaired only when exactly one of the user's timed replay imports (any status, since a
failed import may have created reviews before failing) has a window `[started_at, finished_at]` containing the review's `created_at` (nothing comes from an import before its
upload or after its last status update) with `created_at` within 6 h of either end: the original run starts at
`started_at`, and the legacy admin's "Re-execute Import" re-runs it, ending at the legacy `updated_at`, which it moves months
on, so the whole window proves nothing (6 h is above the p99 of 3.8 h measured on the legacy restore); the review's `updated_at` equals its `created_at` (any later edit changes it); the import's rows for the
book rated 1 or more all carry the same rating (else the new app may have resolved rows differently from legacy); and the
stored rating equals the floor of that fractional rating. Any miss leaves the truncated value. Gaps by design: runs longer
than 6 h match only their nearest end, the middle runs of an import re-executed more than once never match, stuck legacy
imports (pending) never match, reviews created by the legacy `reparse_all` (it leaves the import's `updated_at` alone) never
match, and a relinked review is never
repaired (`Apply::Relink#move_review` bumps `updated_at`). It recalculates each repaired book's summary once, after all
repairs, and does not touch the body, title or timestamps.

It runs after the final `apply` of every pass, before `report`, and it **repeats**: `ReviewMigrator` in sync mode
overwrites legacy-origin reviews from legacy every week, which puts the truncated 3 back. Each pass therefore restores every review the
rule can prove, including the final launch pass, and running it twice in a row changes nothing. Known gap: legacy created no review for a
rating under 1, and replay imports never write reviews, so a 0.25 or 0.5 rating is not restored.

### Finishing legacy imports

Spec §12.8. `bin/rails "books:goodreads_replay:finish_legacy[limit]"` (`FinishLegacyImports`) runs each legacy import
that failed or never finished through the member pipeline. It makes a member import of the same user, linked by
`finishes_legacy_import_id`, from the upload `load` kept. A finished member import is approved automatically once Goodreads confirmed all its new books, and admins can still reject it under Goodreads Imports. The
user sees it in their import history. Run it after `load`. `DRY_RUN=1` lists what it would do; `IDS="73 285"` picks
imports.

- Legacy statuses are read live. An import is skipped when the user later completed a legacy import, or completed any
  upload here, since its file could bring back books they removed. Only the user's newest unfinished import with a
  readable file is finished.
- Rows the stalled legacy import already wrote came over with the data migration, and are skipped as already on the
  user's lists.
- **In production, run it at the cutover only, after the final sync** (`docs/launch-todo.md`, section 5.1). It writes
  into legacy users' lists and reviews, and every `data_migration:sync` rewrites those to match legacy, so an earlier
  run is undone by the next sync.
- A finishing import with rows has already run and is left alone. One an admin rejected stays rejected. One that
  failed before writing any rows starts again, pending review.
- `IDS=` only narrows what is started: a picked import still defers to a newer unfinished import of the same user.
- Run it one import at a time (`[1]`), and let each finish before the next: running imports are skipped, not
  counted. Four at once overloaded the Open Library service on 2026-10-06 (`docs/launch-todo.md`, section 4, "Shared bottlenecks").
  Each import also fetches Goodreads pages for the books it would create, on the fetch line member uploads use.
- Measured on the 2026-10-05 development load (a dry run): 46 unfinished legacy imports. 10 have a later completed
  import, 12 have no file (missing from the legacy bucket, or not a CSV), and 1 has no Goodreads header. That leaves
  23, all stuck in `pending`, with 40,345 rows between them.
- Measured on development on 2026-10-06, one import alone, with the `/resolve` limit and the client's busy retry in
  place (legacy import 732, 167 rows): 153 matched, 14 created, 14 flagged (8%), none parked, and 79 skipped as
  already on the user's lists. It made 15 AI calls and took about 12 minutes with Goodreads verification. Seven
  earlier test imports ran while Open Library was failing, and flagged 17–44% of their rows. They were rejected.

## Dry run

    bin/rails "books:goodreads:resolve_file[/path/to/goodreads_library_export.csv]"
    bin/rails "books:goodreads:resolve_file[/path/to/export.csv,USER_ID]"

Parses and resolves the file exactly as an import would, prints one line per edition (matched book,
created book, flagged reason, failed sources) and rolls everything back. A dry run fetches no Goodreads page: an unmatched edition whose page is
not cached reports "waiting for Goodreads verification". Open Library requests and
matching AI calls are real and are paid for. To reach the deployed Open Library service,
`web-app/.env` needs `OPEN_LIBRARY_SERVICE_URL` and the Cloudflare Access pair
(`CLOUDFLARE_ACCESS_CLIENT_ID`, `CLOUDFLARE_ACCESS_CLIENT_SECRET`); without them every decision
carries "sources failed: open_library" and is capped at medium confidence.
