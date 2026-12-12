# Enrichment workflows

A small Postgres-backed workflow engine that runs book and author enrichment. A **run** is one
execution of a fixed set of **steps** against one record; the rows in Postgres decide what runs
next, and Sidekiq only executes a step when told to. It replaced a set of Sidekiq jobs that each
enqueued the next one, which lost work whenever a message disappeared and could not express "the
book waits for its author" without a database flag and a rake task to rescue strays.

Spec: `docs/superpowers/specs/2026-10-20-books-enrichment-workflows-design.md`. The engine runs two
workflows: `books.author_enrichment` and `books.book_enrichment`. The author steps themselves (what Wikidata, VIAF and the AI step do) are in
`docs/features/books-author-enrichment.md`.

## Where the code lives

| What | Where |
|---|---|
| Tables' models | `app/models/workflow_run.rb`, `workflow_step.rb`, `workflow_dependency.rb` |
| Engine | `app/lib/workflows/` (`Planner`, `Coordinator`, `Dispatcher`, `Recovery`, `Registry`, `Definition`, `Step`, `Outcome`, `Stuck`) |
| Definitions | `app/lib/workflows/books/author_enrichment.rb`, `book_enrichment.rb` |
| Step adapters | `app/lib/workflows/books/steps/` (`Wikidata`, `Viaf`, `AuthorFacts`, `BookFacts`, `Amazon`) |
| Jobs | `app/sidekiq/workflow_step_job.rb`, `app/sidekiq/workflow_recovery_job.rb` (cron, every minute, `config/schedule.yml`) |
| Admin panel | `Admin::Books::WorkflowRunsController`, `app/views/admin/books/workflow_runs/` |
| Test support | `test/support/workflows/` (`TestDefinition`, a Goodreads-shaped diamond; `DispatchHelper`) |

## Tables

- **`workflow_runs`** -- one row per execution. `workflow` (name, e.g. `books.author_enrichment`),
  `definition_version`, polymorphic `enrichable` (`"Books::Author"` / `"Books::Book"`), `status`
  (`running`, `completed`, `completed_with_failures`, `cancelled`), `initiated_by` (who asked:
  `author_importer`, `backfill`, `reject_external_link`, `legacy_job`, ...), `options` (jsonb),
  `parent_run_id`, `started_at`, `finished_at`, `error_summary`. A partial unique index allows
  **one `running` run per (workflow, enrichable)**. The target association is optional on purpose:
  a merged or deleted record must not stop its run from being updated and cancelled. There is no
  `has_many :workflow_runs` on `Books::Book` or `Books::Author` (a new book association needs a
  merger rule); query `WorkflowRun.where(enrichable: record)`.
- **`workflow_steps`** -- one row per step per run. `key`, `queue`, `state`, `attempts` /
  `max_attempts`, `run_after`, `released_at`, `started_at` / `finished_at`, `outcome` (a short
  label), `result` (jsonb the step wrote and later steps may read), `error`, and the coordination
  fields `lease_token`, `lease_expires_at`, `lease_seconds`, `dispatched_at`, `dispatch_count`.
  `(workflow_run_id, key)` is unique.
- **`workflow_dependencies`** -- the edges: `step` waits on `prerequisite_step`, which may belong to
  **another run** (that is how a book will wait for its author). `kind` is `release` or `finish`;
  `satisfied_at` is stamped once and never un-stamped.
- **Ledger link.** `enrichments.workflow_step_id` ties every ledger row written while a step ran to
  that step, whichever provider wrote it (`Current.workflow_step_id`, set around the adapter call).
  It nulls if the step is deleted.

## Step states

`blocked` (waiting on edges) -> `ready` (may be dispatched) -> `running` (a worker holds the lease)
-> `succeeded`, `skipped`, or `failed`. A step can also be `waiting`: it is
held until `run_after` and only the sweep wakes it. The reasons are a rate limit, a place in the VIAF
line, a run planned with `start_after` (the backfill's pacing), and **a failed attempt's backoff**.
`succeeded`, `skipped` and `failed` are terminal.

## Edges and release

A **`finish`** edge is satisfied when the prerequisite is terminal. A **`release`** edge is
satisfied as soon as the prerequisite is **released**: terminal, or earlier, when a step hands off
while it keeps working (`Outcome.wait(time, release: true)`). The VIAF step does this when VIAF is
paused or its turn is more than `CHAIN_PATIENCE` away, so the AI step proceeds now and VIAF's
facts arrive as fills later.

**Pass-through release (Ruling 5).** A step that is still `blocked` becomes released without ever
running when **every** prerequisite is released but its own edges are not all satisfied. That keeps
a chain of waits from holding a dependent hostage behind a step that is itself only waiting. A
step with a mix (one prerequisite still unreleased) keeps waiting.

## Definitions, conditions, options

A definition (`Workflows::Definition` subclass) declares `workflow` name, `version`,
`target_class`, and ordered steps through `add_step`:

| Argument | Meaning |
|---|---|
| `key`, `queue` | The step's name and the Sidekiq queue it dispatches onto. The book workflows' `evidence` step uses the `evidence` queue, a capsule with concurrency 1: its Wikimedia requests share one 1 request/second pace, and parallel steps lost their slot and restarted from scratch. Runs planned earlier keep the queue their step rows were planned with. |
| `adapter` | Anything responding to `call(step:, run:, target:)`; returns a `Workflows::Outcome` or raises |
| `waits_on` | `{prerequisite_key => :finish \| :release}` |
| `max_attempts` | Default 3; the book workflow's `amazon` step uses 7 |
| `lease` | How long a worker may hold the step before the sweep reclaims it (default 10 minutes) |
| `skip_if` | `->(run) { "reason" or nil }`; a string skips the step with that outcome |
| `on_terminal` | `->(step, target) { ... }`, a side effect run when a worker finishes or fails the step |

An adapter returns `Outcome.succeeded(label, result)`, `Outcome.skipped(label)`, or
`Outcome.wait(time, release: false, result: {})`. **Failure is a raise**, so retry and backoff have
exactly one path. `Outcome.wait` requires a time: a nil one would wait forever, since only the sweep
wakes a waiting step.

Run `options` are plain data on the run (`refresh`, `allow_research`, `skip_ai_if_ran`) plus two the
engine reads itself: `start_at` (every step before the named one) and `only` (every step not
listed) are planned already `skipped`, outcome `not_requested`, and released, so edges on them are
satisfied at once. A `lane` option of `priority` moves the steps on the `goodreads_fetch` and `serial` queues to
`goodreads_fetch_priority` and `serial_priority` (`Workflows::Lanes`); Sidekiq drains a priority queue first
inside the same one-thread capsule. Every other queue is left as declared, and the Goodreads step takes
priority gate turns. A reader's new provisional book starts a limited run, `initiated_by: "book_submission"`,
`only` the `goodreads` and `amazon` steps, on the priority lane (`Services::Books::BookSubmissions::StartLookups`).
`BookEnrichment.start` returns an active run untouched, except that a full run (no `only`) supersedes an
active limited submission run, so approval is not blocked by it. Adapters and `skip_if` read the rest from `run.options`. `start_after:` on the
planner holds the run's first steps in `waiting` until that time (the backfill's pacing, the
reject's 10-second delay).

**Conditions are evaluated by the coordinator at advance time**, when a step's edges are all
satisfied, and never by dispatching the step. Dispatching only to skip would put the step at the
back of a queue that may hold tens of thousands of jobs, several times per author.

**`on_terminal` fires only when a worker finishes or fails the step.** A step skipped by
`skip_if`, cancelled, or reclaimed by the sweep never calls it, and a raise from it is logged and
swallowed so dependents still advance. It is a side effect, never a gate. The author workflow uses
it for the transitional legacy hand-off (see below).

## The coordinator protocol

1. **Plan** (`Workflows::Planner.call`, usually through `Definition.start`). One transaction writes
   the run, all steps (`ready` if they have no prerequisites, else `blocked`) and the edges, applies
   `start_at`, and resolves anything already known. **The plan rows are written in the caller's
   transaction**, so a rollback plans nothing, and a crash between commit and plan cannot lose a
   book's enrichment. If the target already has a `running` run for this workflow, `start` returns
   that one (a unique violation from a concurrent planner is treated the same way). `supersede: true`
   cancels the active run first (outcome `superseded`).
2. **Dispatch** (`Workflows::Dispatcher`). `Dispatcher.after_commit(steps)` enqueues
   `WorkflowStepJob` onto each step's queue **after the surrounding transaction commits**, so a
   worker never finds a step still blocked. Redis errors are rescued and logged per step; the step
   stays `ready` with its `dispatched_at` untouched, which is exactly what the sweep looks for. A
   dispatch is a nudge, not a guarantee.
3. **Claim** (`Coordinator.claim`). One conditional UPDATE from `ready` to `running`, setting the
   lease. The **token is the Sidekiq jid**, so a job pushed back by a deploy claims its own step
   again immediately, without waiting out the lease and **without burning an attempt**. A duplicate
   message cannot claim and returns.
4. **Execute.** The adapter runs outside any transaction. `WorkflowStepJob` has `retry: 0`: the
   workflow owns retries. `Sidekiq::Shutdown` is re-raised.
5. **Finish** (`Coordinator.finish` / `fail`). Token-guarded: a worker whose lease was lost writes
   nothing, and the dropped write is logged as a warning naming the step and token (the only symptom
   of a lease shorter than the step's real run time). A raise puts the step in `waiting` with `run_after` set to the backoff, `30 s x 4^(n-1)`
   (30 s, 2 min, 8 min, and so on up to `max_attempts`), and the next sweep after that wakes it; at
   `max_attempts` it is `failed` and released instead. Attempts are per step: 3 by default, 7 for
   `amazon` (about 11 hours of backoff in all, standing in for the weeks the old job kept retrying). **Attempts count failures and expired leases,
   not claims**, so a rate-limit wait or a deploy push-back never uses one up.
6. **Advance** (`Coordinator.advance`). For each edge on a step that finished or was released:
   record it satisfied, lock the dependent `FOR UPDATE` (in id order), and evaluate it: `ready`,
   `waiting` (run_after in the future), `skipped` (its condition), or released through. A dependent
   that comes out skipped or released is advanced in turn. The conditional transitions make the
   advance exactly-once even when two prerequisites finish at the same moment. Every touched run with
   no open step left is closed (`completed`, or `completed_with_failures` if any step failed, with `error_summary` set to the first
   failed step's key and error, cut to 1,000 characters).
   **A `waiting` step is never dispatched from a finish**: only the sweep moves `waiting` to `ready`.
7. **Cancel** (`Coordinator.cancel(run, outcome:)`). Skips every unfinished step with the outcome,
   releases each so nothing downstream waits on it, advances dependents in other runs, and marks the
   run `cancelled`. A deleted target does this with outcome `target_gone`.

## Recovery

`WorkflowRecoveryJob` runs `Workflows::Recovery` **every minute** (queue `default`). Nothing else in
the engine has to survive a crash. Passes, in order, each independent (one that raises is logged and
the next still runs) and each a conditional update or a call through the coordinator, so it can
overlap a worker or another sweep:

1. **cancel** runs whose target row is gone (`target_gone`);
2. **reclaim** `running` steps whose lease expired (the expiry counts as the attempt: back to
   `ready`, or `failed` at `max_attempts`);
3. **wake** `waiting` steps whose `run_after` has passed (back to `ready`, dispatch bookkeeping reset);
4. **re-advance** edges that are satisfiable but were never recorded (an interrupted advance, a raised
   `on_terminal`, a deadlock abort);
5. **close** `running` runs whose steps are all terminal (a leaf whose advance was interrupted would
   otherwise block its target's one-active-run slot for good);
6. **redispatch** `ready` steps never dispatched, or dispatched longer ago than a window that doubles
   with every dispatch: `min(10 min x 2^(dispatch_count - 1), 12 h)`. The doubling keeps a step stuck
   behind a deep queue (the `author_chain` backlog during a backfill) from being re-sent forever;
   a lost message is still recovered at worst after 12 hours. The window resets on wake and reclaim.

## The author workflow

`books.author_enrichment` (definition version 1) wraps the existing services; no adapter enqueues
another step.

| Step | Queue | Waits on | Runs when |
|---|---|---|---|
| `wikidata` | `author_chain` | - | Always (`refresh` from options) |
| `viaf` | `author_chain` | `wikidata` (finish) | Wikidata was `unmatched`, or the run starts here (`start_at: "viaf"`) |
| `wikidata_via_viaf` | `author_chain` | `viaf` (finish) | VIAF returned a QID and the decision does not need review; forced refresh |
| `author_facts` | `author_chain` | `wikidata`, `viaf`, `wikidata_via_viaf` (all **release**) | Always, unless `skip_ai_if_ran` and the ledger shows the AI step ran |
| `author_facts_late` | `author_chain` | `wikidata_via_viaf`, `author_facts` (both finish) | The follow-up Wikidata run finished after `author_facts` **started** |

`author_facts` waits on releases so a VIAF step that waits far off (VIAF patience, 600 s) does not
hold the AI step. `author_facts_late` compares `author_facts.started_at`, not its finish: a
follow-up that lands while the AI step is still running missed it too.

`start` is `Workflows::Books::AuthorEnrichment.start(author, initiated_by:, options:, start_after:,
parent_run:, supersede:)`. Callers: the author importer's `Providers::Enrichment`, `Backfill`, `Identifiers::AdminWrite`,
`BookAuthors::Edit.add` (first-book trigger, `initiated_by: "first_book_link"`, only for an author with no
other books and no run), and `RejectExternalLink` (which supersedes any active run, inside its own transaction, with
`refresh: true`). The old `WikidataJob`, `ViafJob` and `EnrichJob` are shims that plan a run for
messages already in Sidekiq (`EnrichJob` plans `only: ["author_facts"]`), so no old message runs a
step beside an active run; an author with an active run reuses it.

`author_facts`' `on_terminal` calls `Books::Authors::EnrichJob.hand_off`, the **transitional
legacy hand-off** that queues `EnrichBookJob` for books whose latest ledger row is the
`deferred_to_authors` deferral. A later PR removes it: the book workflow now waits on the author
step directly, and nothing in the import path writes that deferral any more.

## The book workflow

`books.book_enrichment` (definition version 5) has six steps, each wrapping an existing service:

| Step | Queue | Waits on | Runs when |
|---|---|---|---|
| `goodreads` | `goodreads_fetch` | - | The book has at least one `book_authors` row; otherwise it is skipped `no_authors` at plan time |
| `evidence` | `evidence` | `goodreads` reaching a terminal state (**finish**; a skipped `goodreads` counts) | Always. `categorize` waits on it |
| `book_facts` | `low` | `goodreads` reaching a terminal state (**finish**), and the `author_facts` step of the runs of authors **linked to the book** that the import created (**release**) | Always |
| `amazon` | `serial` | `goodreads` reaching a terminal state (**finish**) | The book has at least one `book_authors` row; otherwise it is skipped `no_authors` at plan time |
| `categorize` | `low` | `book_facts` and `evidence` reaching a terminal state (**finish**) | Always |
| `categories` | `low` | `categorize`, `book_facts` and `evidence` reaching a terminal state (**finish**) | Always |

The author waits cross runs, so they are passed at plan time rather than declared in the definition; the
`goodreads` waits are in the definition (`waits_on: {goodreads: :finish}`). `start` is
`Workflows::Books::BookEnrichment.start(book, initiated_by:, new_author_ids:, author_names:, options:)`.
It starts an author run (or joins the active one) for each id in `new_author_ids`, whether or not the
book is linked to it, and makes `book_facts` wait on those linked to the book. If the book already has
an active run, that run is returned untouched and the event is logged. A joined author run whose
`wikidata` step is a backfill-paced wait (`waiting`, never attempted, `run_after` in the future) is
pulled forward to now, so the book is not held for days by the backfill's pacing. Dispatch happens after
the outermost commit; the plan rows are written in the caller's transaction.

### The goodreads step

`goodreads` finds the book's Goodreads page and applies it (what a match writes is in
[Books AI Enrichment](./books_enrichment.md) and [Goodreads import](./goodreads-import.md)). It runs
first because both later steps are better for it: `book_facts` gets the page as source material, and
`amazon` gets a trusted ISBN. Whatever the step ends with, a miss or a failure that exhausts its
attempts included, is terminal and so frees them, so a Goodreads outage never holds a book's AI or Amazon step.

- **Known id first.** A book that already holds `books_work_goodreads_id` (legacy data, the Goodreads
  import) goes straight to its page. Most Goodreads-import books therefore cost no fetch at all: the
  import already cached the page. A failed re-check retries once as a search.
- **Otherwise search, filter, pick.** Search by title (then title plus the author's surname once), drop
  rows free filters can tell are wrong (`CandidateFilter`), and let the cheap model pick; only a `high`
  confidence pick counts. The page is then fetched and re-checked against the book, following the
  work's main edition when the pick was a stray edition.
- **One fetch per execution, one gate turn per fetch.** Every fetch takes a turn at the shared
  `Books::Goodreads::FetchGate` through `GateTurn`. A turn that is not due yet ends the execution with
  a wait whose result holds the step's progress (`result["progress"]`), so the step never sleeps on the
  capsule. A cold match costs two turns (search, page), 15 s apart. The daily cap (1,500) and the block
  cooldown are the gate's: a refusal waits until tomorrow or the cooldown's end. The Goodreads import
  draws on the same budget, first come, first served, except for the priority lane: a run with the
  option `lane: "priority"` (see "Options") takes its turns from the reader's slice of the cap
  (`docs/features/goodreads-import.md`, "The priority lane"). The `goodreads_fetch` queue's concurrency of 1 is what makes the gate lock-free.
- **A page it cannot read ends only that book.** A blocked fetch (a 401/403/429, any other status the
  parser cannot read, or a page whose `<title>` is not Goodreads', such as a challenge) closes the gate
  for the cooldown, and the step waits it out once. A second block in a row ends the step as `blocked`;
  a usable search or page in between resets the count. A page Goodreads served (status 200, titled as
  Goodreads) that the parser cannot read (`unparseable`, a search or a book page) ends the step at once
  and leaves the gate open, so every other book keeps fetching. It used to close the gate too, and when Goodreads redesigned its search page (2026-11-01)
  that froze all enrichment for 30 hours. The HTML is kept. After a parser fix, an `unparseable`
  search stored under an older `SearchPage::VERSION` is re-read (`GoodreadsPages::ReparseSearch`)
  before the step fetches it again, and `bin/rails books:goodreads:rerun_unparseable[limit]`
  queues a fresh run for each book whose latest run ended `unparseable` (default 500, oldest first;
  a second run of the task skips books already re-run). The fresh run is a whole run with the old
  run's options, so `book_facts` and `amazon` run again as well, but never with its `lane`: the priority
  lane is for a waiting reader, not a bulk rerun. The rerun tasks skip limited runs started by a book
  submission (`initiated_by: "book_submission"` with an `only` option) altogether, because the approval plans
  the full run and a replay of the limited one would block it.
- **Results.** `matched` with `{matched: true, goodreads_book_id, page_id}`, or `no_match` / `rejected`
  / `blocked` / `unparseable` with `{matched: false}` and one `books.goodreads` ledger row. `book_facts` reads the page named by
  `page_id` and nothing else from the step, so a later re-enrichment can feed the same cached page without
  a Goodreads step in its run.
- **Find and apply are separate** (spec section 10). Find (search, pick, fetch, re-check) costs fetches.
  `Services::Books::GoodreadsEnrichment::Apply` takes a book and a cached page and costs only the
  database; it is idempotent, so a later backfill can run it alone over books whose page is cached and
  matched (the `books_work_goodreads_id` identifier with source `goodreads` joined to
  `books_goodreads_pages`) with no fetch.

### The evidence step

`evidence` runs `Services::Books::Evidence::Gather` and writes one `books.evidence` ledger row (what it
holds is in `docs/features/books_enrichment.md`). It succeeds with outcome `applied` or `nothing_to_apply`
and the result `{"enrichment_id", "qid"}`, where `qid` is the book's stored `books_work_wikidata_qid`
identifier (the row's wikidata section can be nil even when one is stored). A Wikimedia rate limit
becomes a wait (`retry_after` plus up to 30 s of jitter) and writes no row, like the author `wikidata`
step. `bin/rails books:evidence[id]` runs it inline for one book.

### The categorize step

`categorize` runs `Services::Books::Origin::Judge` (the `books.origin` kind, described in
`docs/features/books_enrichment.md`) and writes one ledger row per mode run. It succeeds with the last
row's `reason` (its `outcome` when the reason is blank) and the result `{"enrichment_ids", "applied"}`; a
failed row makes the step raise, so the coordinator retries it. Options read: `"context"` (default
`import` in `books.book_enrichment`, `backfill` in `books.book_categorize`), `"label"`, `"force_judge"`,
and `"force_research"` (read only in `books.book_categorize`; in `books.book_enrichment` that option
belongs to `book_facts`). Research is not allowed when this run's `book_facts` step already researched the
book (an `Enrichment` with that step's `workflow_step_id` and mode `research`), so one import never spends
two web searches on a book. A `books.book_categorize` run has no `book_facts` step, so research is allowed.

### The categories step

`categories` runs `Services::Books::Categories::Judge` (the `books.categories` kind, described in
`docs/features/books_enrichment.md`) and writes one ledger row per mode run. It succeeds with the last row's
`reason` (its `outcome` when blank) and the result `{"enrichment_ids", "applied"}`; a failed row makes the step
raise, so the coordinator retries it. Options read: `"context"`, `"label"`, `"book_facts_researched"` and
`"force_research"` (read only in `books.book_categorize`). Research is not allowed when `book_facts` or
`categorize` already researched the book in this run, so a book gets at most one research call per run across the
three steps. In `books.book_enrichment` the step waits on `categorize`, `book_facts` and `evidence`; in
`books.book_categorize` on `categorize` and `evidence`. The extra `evidence` edge matters under the
`categories_only` scope, where `categorize` is born skipped and would otherwise release `categories` before the
evidence ran.

### The book_categorize workflow

`books.book_categorize` (version 2, target `Books::Book`) has three steps: `evidence` (queue `evidence`, built
with `Steps::Evidence.new(reuse_fresh: true)`), `categorize` (queue `low`, waits on `evidence` **finish**) and
`categories` (queue `low`, waits on `categorize` and `evidence` **finish**).
`Workflows::Books::BookCategorize.start(book, initiated_by:, options: {}, start_after: nil)`
is shaped like the author workflow's `start`: it returns the active run when the book has one. It is for
books that did not come through an import: the origin and categories backfill, and `Books::EnrichBookJob` (the admin
**Enrich With AI** button, `books:enrich_missing` and the deferred hand-off), which starts it with
`"context" => "admin"` after a successful `EnrichBook`.

The `scope` option chooses which judges run, by planning the other step as skipped at plan time:

| `scope` | `categorize` | `categories` |
|---|---|---|
| `origin_only` | runs | skipped `scope_origin_only` |
| `categories_only` | skipped `scope_categories_only` | runs |
| `all` or absent | runs | runs |

Any other value raises `ArgumentError`. When the book already has an active run, `start` returns it and the scope
has no effect. Under backfill scope `all`, each book is planned with the narrowest scope it still needs: one
whose origin judgment is done runs `categories_only`, one whose categories judgment is done runs `origin_only`.

With `reuse_fresh: true` the evidence step does not call `Gather` when the book's latest `books.evidence`
row has `facts["schema_version"] == Gather::SCHEMA_VERSION` and an empty `sources_failed`; it succeeds with
outcome `reused` and the same `{"enrichment_id", "qid"}` result. The default (`false`, used by
`books.book_enrichment`) always gathers.

### Version tolerance

A run planned under version 4 of `books.book_enrichment` (or version 1 of `books.book_categorize`) has no `categories` step (added in version 5 and version 2) and keeps running. A run planned under version 3 has no `categorize` step (added in version 4) and keeps running. A run planned under version 2 has no `evidence` step (added in version 3) and keeps running. A run planned under version 1 has no `goodreads` step (added in version 2) and only `book_facts` and `amazon`, and keeps running after the deploy:
`book_facts` finds no `goodreads` step and runs as it always did (knowledge, then research), and
`amazon` has no `goodreads` edge. Only runs planned after a deploy get that version's step: `goodreads` from version 2, `evidence` from version 3, `categorize` from version 4, `categories` from version 5.

Callers: `DataImporters::Books::Book::Providers::Enrichment` (importer with `enrich: true`, and the
list wizard's text rows) and `Services::Books::GoodreadsImports::PromoteRecords` (admin approval of a
Goodreads import). Member Goodreads imports run with `enrich: false` and plan nothing until approval.
The admin **Enrich With AI** button still queues `EnrichBookJob`, `books:enrich_missing` enqueues
`EnrichBookJob` (which now starts a `books.book_categorize` run after its `EnrichBook` call), and `books:amazon_enrich*` queue or run `AmazonProductEnrichmentJob`; `books:enrich[id]`
runs `Services::Books::EnrichBook` inline. None of them creates a `books.book_enrichment` run. `books:enrich_missing` does
skip a book that has a running book run.

### Adopting deferred books

Before the book workflow, an import with new authors wrote a skipped `books.book_facts` ledger row
with reason `deferred_to_authors`, and the author chain's last step handed the book on. A book whose
latest row is still that deferral has no run, and nothing will release it if its author finished long
ago. `bin/rails books:workflows:adopt_deferred[limit]` (`Workflows::Books::AdoptDeferred`, a one-off
after PR 2 deploys) plans one for each: `initiated_by: "adopt_deferred"`, `only: [book_facts]` so
Amazon is `not_requested`, and `book_facts` waits on the `author_facts` step of every linked author
that has a **running** author run. It never starts an author run: a deferred book whose authors have
none gets a `book_facts` that is ready at once. A book that already has a running book run is counted
as `skipped_active` and left alone, so a second call plans nothing new; once a book's `book_facts` has
run, its newer ledger row takes it out of the deferred set. The limit caps the books planned, lowest
id first.

It has not been needed in production: the 2026-10-21 production backup held no `deferred_to_authors`
rows at all, and nothing writes them since the book workflow shipped, so it is not a launch step. It
goes with the rest of the legacy hand-off in the clean-up PR.

The transitional `Books::Authors::EnrichJob.hand_off` skips any waiting book that has a running book
run, so an adopted book is enriched once, by its run's `book_facts`, not also by `EnrichBookJob`.

## Admin panel

The books admin **book** and **author** show pages have a full-width "Enrichment runs" card, a lazy
Turbo frame (`workflow_runs_list`) served by `Admin::Books::WorkflowRunsController#index`
(`/admin/books/:book_id/workflow_runs`, `/admin/authors/:author_id/workflow_runs`). It shows the
20 newest runs; per run the workflow, status, who started it and when; per step the key, state,
outcome, attempts, the wake time of a waiting step, the error, and for a `blocked` step its
unsatisfied prerequisites, linked to the other record's admin page (the book -> author wait).
Ledger rows (`Enrichment` rows with that `workflow_step_id`) are listed under their step. Access
follows the parent record's `show` policy, so a books-domain viewer can read it.

### Admin: Workflows page

The books admin sidebar has a **Workflows** page (`/admin/workflows`, `Admin::Books::WorkflowsController`,
read-only) for watching a backfill. Top to bottom: runs per workflow by status; for running runs, step
counts by workflow and state, with `waiting` split into *due* and *scheduled* and the latest scheduled
`run_after` as the backfill's rough end; the first 25 rows of `Workflows::Stuck` (with the total); and a
paginated table of every run (50 per page, newest first) filtered by workflow, status, initiated by, and
"has a step in state X". A run id opens `/admin/workflows/:id`: the header (definition version, target,
parent run, options) and the step table, which there also shows `run_after`, dispatch and start/finish times
and each step's `result`. Every query is limited to runs whose `enrichable_type` starts with `Books::`;
another domain's run is a 404 here. The per-run markup is the `workflow_runs/_run` partial the record frame
also renders, and `Workflows::RunDisplayData` loads its ledger rows and targets for both.

## `workflows:stuck`

```bash
bin/rails workflows:stuck        # grace period 6 hours
bin/rails "workflows:stuck[2]"   # 2 hours
```

Prints one line per step that needs a person. It lists **overdue** work, not old work: a backfill
plans tens of thousands of runs seconds apart and a VIAF step can wait weeks for its turn, so age
alone would list a healthy queue. Per state:

- `failed`: finished in the last 7 days, whatever its run's status (a book run can sit behind a failed
  author step);
- `waiting`: `run_after` passed more than the grace period ago, so the sweep did not wake it (a far-future
  `run_after` is not listed);
- `blocked`: every unsatisfied prerequisite is already released (release edge) or terminal (finish
  edge), so it should have advanced; a step behind a prerequisite that is legitimately still open is not
  listed;
- `ready`: not dispatched for longer than the longest redispatch window (12 hours) plus the grace period;
- `running`: past its lease (the sweep reclaims these within a minute, so one that stays here means the
  sweep is not running).

The same rows come from `Workflows::Stuck.call(older_than:)`. The recovery sweep handles the common
failures itself; a row here is an exhausted step or one even the sweep cannot move.

## Adding a step to a workflow

The shape the Goodreads work needs, and the one `Workflows::TestDefinition` keeps under test:
independent steps `a` and `b`, and `c` waiting for `a` to finish and `b` to release, reading `a`'s
result. For example, a `goodreads` step in the book workflow (the same applies to the author workflow):

1. Write an adapter under `app/lib/workflows/books/steps/`: a class with
   `call(step:, run:, target:)` that wraps an existing service and returns an `Outcome`. A rate
   limit returns `Outcome.wait(time)` (add `release: true` if dependents should not wait); a real
   failure raises. Put anything later steps need into `result` (jsonb, string keys).
2. Declare it in the definition with `add_step key: :goodreads, queue: :goodreads_fetch,
   lease: 5.minutes, adapter: Steps::Goodreads.new`. Add the queue to `config/sidekiq.yml` if it is
   new.
3. Make dependents wait: `waits_on: {goodreads: :finish}` (or `:release`). A dependent reads the
   prerequisite with `run.step(:goodreads).result`.
4. Use `skip_if: ->(run) { "reason" if ... }` for a step that should not run; it is evaluated at
   advance time, never by dispatch.
5. **Bump `version`** on the definition when the step set changes. It is recorded on the run, but
   nothing reads it: adapters, `skip_if` and `on_terminal` always come from the *current* definition,
   and a step key missing from it is finished as `unknown_step`, never wedged. So an adapter or
   `skip_if` must tolerate a step missing from a run planned under an older definition: use
   `run.steps.find_by(key:)` and treat nil as "not present", never `run.step(:key)` followed by a
   method call. The Goodreads change has to follow this for runs already in flight.
6. Test with `Workflows::TestDefinitionHelpers` and `stub_workflow_dispatch` (Sidekiq runs inline in
   tests, so an unstubbed dispatch runs the whole workflow). The helper `workflow_run` is the
   memoized run; `plan_other_run` plants a second one for cross-run waits.

Rules to keep: an adapter never enqueues another step or job; side effects that must not block
dependents go in `on_terminal`; and a cross-run wait is expressed as an edge to the other run's
step, not a flag on a record.
