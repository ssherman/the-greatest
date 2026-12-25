# Work queue core

The shared claim-and-lease engine that hands an agent a batch of rows, under one lease token, from any table a queue describes. It names no model, domain or status; a queue plugs in through a definition. Code: `web-app/app/lib/services/work_queue/`. Specs: `docs/superpowers/specs/2026-12-05-corrections-agent-queue-design.md` and `docs/superpowers/specs/2026-12-16-agent-queues-shared-core-design.md`.

## The pieces

- `Services::WorkQueue::Definition`: what a queue says about itself (below).
- `Services::WorkQueue::Claim`: leases up to `limit` (1 to 25, default 10) rows with `FOR UPDATE SKIP LOCKED`, so two agents never share a row. It tops a batch up over up to 3 passes when rows are given up on or closed by the queue.
- `Services::WorkQueue::Lease`: the lease rules, in two forms (below). Writes with `via: "api"` follow a token rule and need a valid note (else invalid, 422). The admin page (`via: "admin_ui"`) needs neither, so an admin can act on a row an agent holds. It also holds `unleased`, the "no live lease" condition the claim and the queues share.
- `Services::WorkQueue::Handover`: the "needs a person" life cycle that match decisions and duplicates use; corrections, unapproved lists and book submissions keep their own, and enrichment has none. `skip` hands a row to a person, `give_up` marks rows the agents abandoned, `return_to_queue` is the admin button. Duplicates have a Needs a person tab and match decisions a Needs a person filter. Each queue's own `Queue.return_to_queue` is a one-line call to it.
- `AgentQueued` (`app/models/concerns/agent_queued.rb`): the model side, included by `MatchDecision` and `DuplicateCandidate`. It adds `claimed_by`, the `needing_a_person` scope and the `held?` and `needs_person?` methods. The model defines `queue_open` (a scope) and `queue_open?`: the rows an agent could still act on.

A lease lasts 30 minutes unless the queue's definition says otherwise. A row handed out 3 times without an answer is given up on.

## Two token rules

| Rule | Method | Who uses it | A write through the API needs |
|---|---|---|---|
| Strict | `lease_failure` | corrections, unapproved lists, book submissions | The live matching token. A missing, wrong or expired token is a conflict (409). |
| Holder | `holder_failure` | match decisions, duplicate pairs | A token only while the row is held, meaning still open and under a live lease. |

The holder rule is for rows that are also acted on outside a queue run: an agent undoes a wrong link on a decision it never claimed, and an admin asks an agent to fix a single row. It works like this:

| The row, when an API write arrives | Token needed |
|---|---|
| Held: open, with a lease that has not run out | Yes, the matching one; otherwise 409 |
| Not held: never claimed, the lease has run out, or the row is closed | No. But a token that is sent must match, so a row someone else has since claimed is a 409 |

A late answer therefore still counts when nobody else has taken the row. The admin page never needs a token under either rule. The queue's tools take `lease_token` as an optional field, which also keeps a prompt pasted before the queue existed working.

Enrichment uses neither rule; see "Enrichment: the fifth queue".

## The definition's fields

| Field | Meaning |
|---|---|
| `model` | The row's class. Rows need `lease_token`, `lease_expires_at`, `claimed_by_id` and the counter column. |
| `claimable` | Lambda returning the rows the queue may hand out (the core adds "no live lease"). |
| `order` | Passed to `.order`. |
| `give_up` | `->(ids) {}`: closes rows already handed out `max_claims` times. |
| `keep` | Optional `->(row) {}`: false means the queue closed the row itself. |
| `claim_columns` | Optional hash of extra columns written with the lease on every row handed out, before `keep` is asked (default none). Enrichment uses it to set `status: :claimed`. |
| `counter` | Column counting hand-outs (default `claims`). |
| `max_claims` | Default 3. |
| `lease_duration` | Default 30 minutes. |

## Corrections: the first queue

`Services::Corrections::Queue` is the example: `claimable` is pending corrections, ordered oldest first, and `give_up` moves a row to `needs_human` with the note `abandoned by agents`. `Queue.claim(user:, domain:)` narrows to the domain's correctable types. The five admin tools that work the queue (`claim_corrections`, `get_correction`, `resolve_correction`, `reject_correction`, `skip_correction`) and `file_correction`, which lets an agent add an agent-filed correction (`source: agent`, folded into the book's open unleased pending one, refused while any correction on the book is leased), the admin page's "Needs a person" tab and the Copy prompt are in `docs/features/mcp-server.md`, "The corrections queue".

## Unapproved lists: the second queue

`Services::Lists::Intake::Queue` puts unapproved books lists on the same core: `claimable` is `Books::List` rows that are `unapproved`, not waiting on `activate_after_audit` and with no `needs_human_at`; `lease_duration` is `ListAudit::LEASE` (3 hours); a claim takes 1 to 3 lists (default 1), or one named list through `list_id`, which is an admin saying "do this one" and so refuses a list another agent holds; `give_up` sets `needs_human_at`. `Queue.return_to_queue(list)` clears `needs_human_at` and the claim count. Tools, outcomes and pages: `docs/features/list-audits.md`, "The unapproved lists intake queue".

## Match decisions: the third queue

`Services::MatchDecisions::Queue` puts books match decisions on the core, with the holder rule. A claim takes 1 to 25 decisions (default 10), or only one kind when `entity` names it, and lasts one hour (`Queue::LEASE`), because splitting a mixed author takes much longer than confirming a link. Order is oldest first. `give_up` moves a decision to "needs a person" with the reason `abandoned by agents`, added on a new line after an earlier reason and standing alone when there is none. It keeps `lease_token` and clears only `lease_expires_at`: the last holder may still be finishing a long split, and its matching late token can still record the result, while any other token is a 409.

`claimable` starts from the decisions needing review that are not verify runs (flagged, not reviewed, `verify` false, one of the domain's finders) and leaves out those already waiting for a person, then subtracts:

- Wikidata and VIAF decisions decided by fallback, which means the AI call failed. Research cannot settle them, because the author's link step has to run again (`books:authors:clear_decision_queue`);
- decisions to create a new record whose record does not exist yet, such as a Goodreads edition still waiting for its page. They become claimable once the record appears;
- a decision whose subject has any other decision with an unexpired lease, open or closed. The guard is per subject: one author is never worked by two agents. Closed rows count, because rejecting a link closes that decision and re-runs the author's link step seconds later, which can flag a new decision while the first agent is still moving books. One claim pass may hold both of an author's decisions, since that is one agent.

`Queue.waiting(domain)` is what a claim would hand out right now, and `Queue.needing_a_person(domain)` is the open decisions agents gave up on or skipped.

**Skip.** `Services::WorkQueue::Handover.skip` keeps the decision open, sets `needs_human_at` and `needs_human_reason` (1 to 1,000 characters) and clears the lease. A decision that is closed or already waiting for a person is a 409. The reason has its own column so it survives a return to the queue and tells the next agent what was already tried. A review note never overwrites it.

**Return to queue.** `Queue.return_to_queue(decision)` clears `needs_human_at` and the claim count and keeps the reason. It is the admin page's button; it returns false unless the decision is still waiting for a person.

**Status codes.** A decision held by someone else or already closed for the action asked is a 409, so every queue answers the same way: `review_match_decision` on a reviewed decision, `reject_match_decision_link` on one already rejected, `skip_match_decision` on one closed or already waiting. A 422 stays "refused for the reason given". `reject_match_decision_link` still works on a link that was confirmed or never flagged, because that is how an agent undoes a wrong link it meets elsewhere. Rejecting a link also rejects related decisions for the same author, which another agent may hold; that agent's next call answers 409 and it moves on.

Closing a decision does not touch its lease. Held and waiting both require the decision to be open, so a lease or `needs_human_at` left on a closed row is ignored for that row's own state and stays as a record of what agents could not settle. An unexpired lease still keeps the subject's other decisions out of the queue until it lapses (the one-author guard above counts closed rows), so closing code must not clear it.

The tools, prompt and admin page are in `docs/features/mcp-server.md`, "The match decisions queue and identifiers", and `docs/features/import-finder.md`.

## Duplicate pairs: the fourth queue

`Services::DuplicateCandidates::Queue` puts pending books duplicate pairs on the core, with the holder rule. Music and games have no agent queue: their pairs are only worked on the admin page. A claim takes 1 to 25 pairs (default 10), or only one kind when `item_type` is `Books::Book` or `Books::Author`, and lasts one hour (`Queue::LEASE`). Order is oldest first, then by id. `give_up` is `Handover.give_up`: a pair handed out 3 times without an answer goes to "needs a person" with the reason `abandoned by agents`, keeping its token as match decisions do.

`claimable` is the domain's pending pairs with no `needs_human_at`, minus the pairs that name a book the Goodreads re-import is about to empty and delete (`Services::DuplicateCandidates::BeingRebuilt`, see `docs/features/import-finder.md`). There is no per-subject guard like the one for match decisions: two agents can hold two different pairs that name the same record, and the second merge or dismiss then finds its pair changed (below). `Queue.waiting(domain)` is what a claim would hand out right now, and `Queue.needing_a_person(domain)` is the pending pairs agents gave up on or skipped.

**Writes.** Merge and dismiss through the API check, in this order: the pair is still pending (else 409, "already merged" or "already dismissed": drop it and move on), the holder rule (409), then that the record ids sent are exactly the pair's (else 422, "this pair changed"). Skip is `Handover.skip`. A pair is held while it is pending and its lease has not run out. A pair nobody holds needs no token, which is how an agent dismisses a namesake pair it never claimed after a split. Merge checks without a row lock, because the mergers refuse to run inside a transaction; dismiss locks the pair.

**A merge elsewhere.** `RecordMerge` moves a pending pair onto the surviving record in place, keeping the pair's id. It also clears `needs_human_at`, the reason and the claim count, because the pair asks a different question afterwards, and keeps the lease so an agent holding the pair can still answer it. If the moved pair would equal an existing one, it is deleted instead.

**Shared controller code.** The books API controllers for duplicate pairs and match decisions share `Api::V1::Admin::Books::LeasedQueue`: the `lease_token` parameter (up to 100 characters), the claim `limit` (an integer from 1 to 25, else 400), the skip `reason`, and `render_failure`, which turns a `:conflict` result into 409 and any other failure into 422.

The tools, prompt and admin page are in `docs/features/mcp-server.md`, "The duplicate queue", and `docs/features/import-finder.md`.

## Enrichment: the fifth queue

`Services::EnrichmentQueue::Claim.call(kind:, user:, limit:)` keeps its signature and builds a definition for one kind: `claimable` is that kind's pending rows and claimed rows whose lease ran out, ordered by priority then id; the counter is `attempts` with a limit of `EnrichmentRequest::MAX_ATTEMPTS`; the lease is `EnrichmentRequest::LEASE`; and `claim_columns` sets `status: :claimed`, so a handed-out row is marked claimed in the same transaction. The user may be nil, for the paid research worker.

A row given up on is closed as `skipped` / `abandoned`, a row whose record is gone is deleted, and a row whose gap was filled meanwhile is closed as `done` / `no_longer_needed`. Giving up closes the row, so this queue has no "needs a person" and does not use `Handover`.

Submit and Skip use neither token rule. They check that the row's status is `claimed` and its token matches, not that the lease is still live. A late answer therefore counts as long as nobody has re-claimed the row, and a repeated submit with the same token is a success while the row is still `submitted`. Once the apply job has closed the row its token is gone and the repeat is a 409. The strict rule would turn a late answer away, and neither rule knows the `submitted` status, which is what makes the repeat safe. Details: `docs/features/enrichment-queue.md`.

## Book submissions: the sixth queue

`Services::Books::BookSubmissions::Claim.call(user:, limit:)` keeps its signature and hands a definition to the core. `claimable` is `BookSubmission.reviewable`: a reader's request with a review pending, or one with no book (`needs_details`, `failed`); admin-requested rows are never handed out and a row flagged `needs_human` is not one of them. Order is oldest first, then by id; the lease is 30 minutes; the counter is `claims`, and a row handed out 3 times is given up on. `claims` is its own column because `attempts` belongs to the lookup's retry schedule.

Giving up moves a row to `needs_human` with the note `abandoned by agents`, stamped `reviewed_via: system` with no reviewer, and clears the lease. A skip also moves a row to `needs_human`, with the agent's reason. The review status is this queue's "needs a person", so it does not use `Handover`. It uses the strict token rule, through the shared `lease_failure` and `guard`.

`Services::Books::BookSubmissions::Lease` forwards the result shape and the shared lease rules (`success`, `failure`, `via!`, `lease_failure`, `guard`) and keeps what is the queue's own: the acting reviewer (`acting`), the columns a decision stamps (`closing`), the note and sources input rule with its source-URL checks, and the message that refuses admin-requested rows. The claim and the model's `claimable` scope, which the API's `claimable` count reads, both use the core's `unleased` condition, so they cannot drift.

## Queues that stay off the core

- **List audits** (`docs/features/list-audits.md`) have their own claiming, built on the audit history, which is already safe for parallel agents.
- **Goodreads repair verdicts** (match, author and row-move reviews) stay as they are: nothing was waiting in them, and only the old-site Goodreads repair adds rows.
- **Series cleanup** is a prompt to browse series and has no per-row queue to claim from.
