# Goodreads import recovery: deploys and crashes no longer strand an import

## Why

The books site launches in a few days, and the member Goodreads import (`/my/goodreads-import`) becomes the only
import path; the old site's import is switched off. An audit on 2026-12-12 found one way a member's import gets
stuck with no one told:

- **A deploy mid-run strands it.** Production gives Sidekiq 30 s to stop, then pushes running jobs back onto the
  queue (`deployment/README.md`, "Worker Service"). The pushed-back `Books::Goodreads::RunImportJob` runs again, but
  `RunImport` only claims an import from `queued` or `verifying`. Mid-run the import is `parsing`, `resolving` or
  `writing`, so the job returns `:not_claimed` and the import sits there. The member watches a spinner. The admin
  page offers Rerun only after `stuck_after` (2 h), and no email is sent. Every merge to main deploys, so after launch
  this happens to whoever is importing at the time.
- **A crash or out-of-memory kill loses the job outright.** Same result, and nothing re-queues it.
- **A lost wake-up leaves an import in `verifying`.** `SettleEditionsJob` resumes a waiting import once its last
  Goodreads page settles. The fallback for a lost resume (`RunImport.resume_waiting`) and for an edition whose fetch
  job was lost lives in `Books::Goodreads::VerifyUnverifiedJob`, which only runs when someone runs
  `books:goodreads:verify_unverified` by hand.

Success: no member import stays stuck because of a deploy or a crash, without anyone watching the admin page.

## Goals, non-goals, anti-goals

- Goal: a deploy mid-run costs a member nothing visible beyond the restart.
- Goal: a crashed run, or a lost wake-up, recovers by itself within about 10 minutes of going quiet.
- Non-goal: changing what an import matches, creates or writes.
- Non-goal: changing the admin "stuck" flag or the Rerun button. They stay as the manual fallback.
- Non-goal: scheduling the rest of `VerifyUnverifiedJob` (re-checking every unverified provisional book). That
  spends Goodreads fetch budget, and Shane runs it deliberately.
- Anti-goal: two runs of one import going at once. Every recovery path must hand over the import, never start a
  second run beside a live one.

## Approaches considered

1. **Hand the import back on shutdown** (the `RankingConfigurations::RefreshJob` pattern). Covers deploys only.
2. **(1) plus a scheduled sweep.** Covers deploys, crashes and lost wake-ups. **Chosen:** after launch nobody should
   have to watch the admin page, and the sweep is a small addition.
3. **Let the pushed-back job carry on because it keeps the same job id.** Same coverage as (1), adds a column, does
   nothing for crashes. Dropped.

## Design

### 1. Hand back on shutdown

`Books::Goodreads::RunImportJob` rescues `Sidekiq::Shutdown`. It sets the import back to `queued`, but only if the
import is still in `parsing`, `resolving` or `writing` (a conditional `update_all`, so a run that already finished,
failed, or was rejected keeps its state). Then it re-raises, so Sidekiq still pushes the job back. The pushed-back job
claims the import from `queued` and runs it again from the top. Every phase is already safe to re-run: written rows
are skipped, settled editions are reused from the cache, and library writes skip what is there.

`Sidekiq::Shutdown` is not a `StandardError`, so the existing `rescue => e` in `RunImport`, `ResolveImport` and
`ResolveEdition` already lets it through without failing the import. Keep it that way. A test should pin it.

### 2. Heartbeat

A running import touches its own row (`updated_at`) as it makes progress: after each edition in `ResolveImport`, and
every few hundred rows in `ParseRows`. The phase changes already update it. No new column: `updated_at` is only
written by the run itself while the import is in progress. (Builder's call if a dedicated column turns out cleaner.)

### 3. The sweep: `Books::Goodreads::RecoverImportsJob`, every 10 minutes (`config/schedule.yml`)

1. **Quiet runs.** For each **member** import in `parsing`, `resolving` or `writing` whose `updated_at` is older than
   `recover_after` (30 minutes, in `config.x.goodreads_imports`): set it to `queued` with a conditional update (same
   id, same status, same `updated_at`), and queue `RunImportJob` only if that update took. No single edition comes
   close to 30 minutes, so a live run is never taken over. If a slow run were ever handed over anyway, its next phase
   change fails its conditional claim and it stops as `:superseded`; that guard already exists.
2. **Lost wake-ups.** `RunImport.resume_waiting`, which queues a run for every `verifying` import that waits on
   nothing. It is cheap and already safe to call repeatedly.
3. **Lost fetches.** For editions waiting on Goodreads (`verification_pending`) that an in-progress import names, and
   that have waited longer than `VerifyUnverifiedJob`'s stuck window (a full day's fetch line plus an hour): queue
   `FetchPageJob`, or `SettleEditionsJob` when the page is already cached. This is the same rule `VerifyUnverifiedJob`
   uses, narrowed to editions a member is waiting on. Share that code rather than copy it.

Only member imports (which includes finishing-legacy imports): replay imports never go through `RunImport`'s phases.

## Testing

- Minitest for the job's hand-back: a shutdown in each in-progress phase leaves the import `queued` and re-raises; a
  shutdown after the import completed, failed or was rejected changes nothing.
- Minitest for the sweep: a quiet import is re-queued once; a recent one, a `verifying` one and a replay import are
  not; a lost wake-up is resumed; a long-waiting edition gets a fetch.
- A test that `Sidekiq::Shutdown` passes through `RunImport` without failing the import.
- No Playwright test: nothing a member or admin sees changes.

## Docs

Update `docs/features/goodreads-import.md`, "Member import" → "The run": the hand-back and the sweep, replacing the
sentence that says the verify sweep resumes lost resumes. Update its `docs/manifest.yml` summary only if it no longer
fits.

## Left to the builder

- The exact touch frequency in `ParseRows`.
- Whether the shutdown rescue lives in the job or in `RunImport` (the precedent, `RefreshJob`, puts it in the job).
