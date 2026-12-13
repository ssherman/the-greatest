# Work queue core

The shared claim-and-lease engine that hands an agent a batch of rows, under one lease token, from any table a queue describes. It names no model, domain or status; a queue plugs in through a definition. Code: `web-app/app/lib/services/work_queue/`. Spec: `docs/superpowers/specs/2026-12-05-corrections-agent-queue-design.md`.

## The pieces

- `Services::WorkQueue::Definition`: what a queue says about itself (below).
- `Services::WorkQueue::Claim`: leases up to `limit` (1 to 25, default 10) rows with `FOR UPDATE SKIP LOCKED`, so two agents never share a row. It tops a batch up over up to 3 passes when rows are given up on or closed by the queue.
- `Services::WorkQueue::Lease`: the lease rules. Writes with `via: "api"` need the live matching token (else conflict, 409) and a valid note (else invalid, 422). The admin page (`via: "admin_ui"`) needs neither, so an admin can act on a row an agent holds.

A lease lasts 30 minutes. A row handed out 3 times without an answer is given up on.

## The definition's fields

| Field | Meaning |
|---|---|
| `model` | The row's class. Rows need `lease_token`, `lease_expires_at`, `claimed_by_id` and the counter column. |
| `claimable` | Lambda returning the rows the queue may hand out (the core adds "no live lease"). |
| `order` | Passed to `.order`. |
| `give_up` | `->(ids) {}`: closes rows already handed out `max_claims` times. |
| `keep` | Optional `->(row) {}`: false means the queue closed the row itself. |
| `counter` | Column counting hand-outs (default `claims`). |
| `max_claims` | Default 3. |
| `lease_duration` | Default 30 minutes. |

## Corrections: the first queue

`Services::Corrections::Queue` is the example: `claimable` is pending corrections, ordered oldest first, and `give_up` moves a row to `needs_human` with the note `abandoned by agents`. `Queue.claim(user:, domain:)` narrows to the domain's correctable types. The five admin tools (`claim_corrections`, `get_correction`, `resolve_correction`, `reject_correction`, `skip_correction`), the admin page's "Needs a person" tab and the Copy prompt are in `docs/features/mcp-server.md`, "The corrections queue".

## Unapproved lists: the second queue

`Services::Lists::Intake::Queue` puts unapproved books lists on the same core: `claimable` is `Books::List` rows that are `unapproved`, not waiting on `activate_after_audit` and with no `needs_human_at`; `lease_duration` is `ListAudit::LEASE` (3 hours); a claim takes 1 to 3 lists (default 1), or one named list through `list_id`, which is an admin saying "do this one" and so refuses a list another agent holds; `give_up` sets `needs_human_at`. `Queue.return_to_queue(list)` clears `needs_human_at` and the claim count. Tools, outcomes and pages: `docs/features/list-audits.md`, "The unapproved lists intake queue".

## Later moves

The enrichment queue (`docs/features/enrichment-queue.md`) and book submissions (`docs/features/mcp-server.md`) keep their own claim code for now. Each moves onto this core in a later change, supplying a definition and keeping its own API.
