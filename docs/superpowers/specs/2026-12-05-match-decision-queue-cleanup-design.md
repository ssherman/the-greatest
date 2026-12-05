# Match decision queue cleanup

Date: 2026-12-05. Status: approved by Shane 2026-12-05 (approach A, short design).

## Why

The books **Match Decisions** queue (`/admin/match_decisions`, and `list_match_decisions` over the admin
MCP) held **17,616** pending decisions in production on 2026-12-05. Shane did not know what they were
for or what to do about them. Almost all of it is work nobody needs to do:

| Pending in production, 2026-12-05 | Count | What it means |
|---|---|---|
| Wikidata link, unmatched, decided by the AI | 11,378 | No candidate was trusted; **nothing was written** |
| Wikidata link, unmatched, AI fallback | 1,402 | The OpenAI call failed (mostly `status=429`); never judged |
| Wikidata link, matched, medium/low | 3,360 | Link and facts **were written** |
| VIAF link (all kinds) | 992 | The same split, smaller |
| Book / author finder | 484 | Book submissions and new authors |

About 11,000 of these were recorded on 2026-11-30, when a bulk run enriched a large batch of older authors.
Measured on the dev copy (restored around 2026-11-26): 1,021 of 3,153 pending Wikidata decisions
belong to authors who already have a newer Wikidata decision, so a third of the queue is stale.

Shane's ruling (2026-12-05): an author with no Wikidata match is fine to leave without Wikidata facts,
ranked authors included. Nobody needs to go hunting for the right person on an unsure "no match".

## Goals

1. Wikidata and VIAF "no match" decisions stop entering the queue.
2. A newer decision for the same author takes that author's older pending decisions of the same
   kind out of the queue.
3. An OpenAI rate limit in the Wikidata or VIAF resolver makes the step wait and retry, the way a
   Wikimedia rate limit already does, instead of recording a fallback "no match".
4. A one-time command clears what is already pending under the old rules and re-runs the authors
   whose last Wikidata or VIAF attempt was a fallback.
5. What remains (about 4,800: matched-but-unsure links plus book/author finder decisions) is the
   queue the existing Copy prompt agent works.

## Non-goals

- The book and author finders (`DataImporters::Books::{Book,Author}::Finder`). Their rules, and the
  book-submission and Goodreads paths that set `needs_review` themselves, are unchanged. Book finder
  fallbacks from OpenAI 429s exist too (518 on dev) and are left for another time.
- Music and games decisions.
- A "use this candidate" button on the review page.
- Reviewing the remaining ~4,800. That is the agent's or Shane's work after this ships.

## Anti-goals (a failure even if it works)

- Unflagging a **matched** Wikidata or VIAF decision by any path other than review. Those wrote
  facts on the author, and they are the reason the queue exists.
- Setting `reviewed_at`, `reviewed_by` or a `verdict` on anything cleared. "Reviewed" must keep
  meaning a person or agent looked.
- Starting thousands of workflow runs at once.
- A one-time command that does harm, or double-starts runs, when it is run twice.

## Approaches

- **A. Fix the rule at the source, then clean up once (picked).** The three rule changes (goals
  1–3) plus a one-time, dry-run-first command (goal 4). The queue stays small after future bulk runs.
- **B. Bulk-clear now, no code change.** Cheap, but the next bulk run refills it (2026-11-30 added
  ~11,000 in a day).
- **C. Hide "no match" in the default queue view.** The rows stay pending forever and every count
  (agent prompt, backfill report) still includes them. It hides the problem rather than fixing it.

Shane picked A on 2026-12-05.

## Design

**Flag rule (goal 1).** In `Services::Books::Authors::ResolveWikidata#record` and
`ResolveViaf#record`, `needs_review` becomes: matched with medium or low confidence, or decided by
`fallback`. Unmatched AI decisions are never flagged. `EnrichFromWikidata`'s held-QID conflict
(which flags a matched decision after the fact) is unchanged.

**Supersede (goal 2).** When either resolver records a decision, it sets `needs_review: false` on
that author's older **unmatched** decisions **of the same finder** that are still pending
(`needs_review` true, `reviewed_at` nil). Reviewed decisions are never touched. This also clears an
old fallback the moment its author's re-run records a real answer.

A pending **matched** decision is never superseded (tightened while planning, 2026-12-05). On dev,
15 pending AI-picked links had a newer `certain` decision for the same pick, but the newer one rests
on the identifier the unsure pick wrote: a re-run's held-id stage reads it back as certain. Clearing
the old one would hide a pick no one checked. A matched decision leaves the queue only by review.

**Rate limit waits (goal 3).** `Services::Ai::Tasks::BaseTask` rescues every error into
`Services::Ai::Result.new(error: e.message)`, so the error's class is lost. Carry it through
additively (for example, the exception or a `rate_limited?` flag on `Result`) and do not match on
message text. When the resolver's AI call was rate limited, the resolver raises instead of recording
a fallback. `EnrichFromWikidata` / `EnrichFromViaf` treat it the way they already treat their
Wikimedia / VIAF rate limits: nothing is recorded when no decision exists yet, an identifier restored
this run is taken back, and the exception propagates. The step adapters turn it into
`Workflows::Outcome.wait` without using an attempt. Any other AI error still records a flagged fallback.

**One-time command (goal 4).** A rake task under `books:`, dry run by default, applying only with an
explicit flag. Scoped to the `ResolveWikidata` and `ResolveViaf` finders and to pending decisions only.
It:

1. unflags pending unmatched decisions not decided by `fallback`;
2. unflags pending unmatched (fallback) decisions that have a newer decision of the same finder for
   the same author;
3. starts a paced author workflow run for each author whose **latest** decision of a finder is a
   fallback: from the Wikidata step for a Wikidata fallback (VIAF was skipped after it, so the
   chain must run on), and from the VIAF step for a VIAF fallback; `refresh: true`,
   `skip_ai_if_ran: true`, paced like the existing author backfill;
4. prints counts for each of the three, in both modes.

The fallbacks themselves stay pending until their re-run supersedes them. Running it twice is safe:
steps 1–2 find nothing, and `AuthorEnrichment.start` returns an author's active run instead of
planning a second.

**Agent prompt (goal 5).** `config/mcp/books/prompts/match_decisions.md.erb`: the "unmatched" bullet
for Wikidata/VIAF now only meets failures. It tells the agent to skip them: the author's next run
supersedes them, and reviewing one would take it out of the one-time command's re-run selection
(pending fallbacks only). The counts in the prompt change by themselves.

**Docs.** `docs/features/books-author-enrichment.md` and `docs/features/import-finder.md` state the new
flag and supersede rules for the two resolvers. Add the one-time command to `docs/launch-todo.md`,
since it is a manual step after the merge.

## Left to the builder

- The exact shape of the rate-limit signal on `Services::Ai::Result`, and the wait length
  (OpenAI's 429 may not carry a usable `Retry-After`; a fixed wait with jitter is fine). Shane
  confirmed on 2026-12-05 that these 429s are rate limits, not billing: the API account is funded
  for months, so a wait that never clears is not a case to design for.
- The rake task's name and output format.
- Whether the supersede update lives in each resolver or in one small shared service.
