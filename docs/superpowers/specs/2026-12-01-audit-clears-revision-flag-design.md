# The audit can clear `items_need_revision` when the rows match

Short design (small change). Books only.

## Why

`lists.items_need_revision` marks a list whose books do not match its source. The audit agent can set it
but never clear it: `Services::Lists::AdminUpdate` refuses `false` (2026-11-22), and only the admin edit
form clears it. That rule was written when the agent only reported mismatches. Now it repairs rows itself
(list item tools, `request_book`, the series rules), so the flag mostly means "the agent found and fixed
something", and Shane has to untick it by hand on every list. After the 2026-12-01 re-audits, six lists
(431, 356, 1150, 533, 578, 253) carried it, most with nothing left to fix.

## Goal

When an audit leaves every row matching the source, the agent clears the flag as part of finishing, and
the audit records it.

## Non-goals and anti-goals

- **No free clearing.** `update_admin_list` still refuses `false`. The flag cannot be cleared mid-audit or
  outside an audit. That is the failure the 11-22 rule guards against: an agent hiding its own unfinished work.
- No change to the admin form.
- No change to who may set the flag.

## Approaches considered

1. **`finish_list_audit` takes `rows_match_source: true` (chosen, Shane 2026-12-01).** The flag is cleared
   only by a finished `verified` audit with nothing pending, and the clear lands in that audit's `after`
   snapshot and `changes`.
2. **Allow `false` in `update_admin_list`.** Smaller, but the flag could be cleared at any point and is not
   tied to the rows matching. Rejected.

## Design

- `POST /api/v1/admin/list_audits/{id}/finish` (MCP `finish_list_audit`) accepts an optional
  `rows_match_source`, a JSON boolean. Any other type is 400. Omitted or `false` means today's behaviour.
- With `true`, `Services::Lists::Audits::Finish` (inside its existing lock, before it takes the `after`
  snapshot) sets the list's `items_need_revision` to false. The diff then records
  `items_need_revision: true → false` in the audit's `changes`. A list that was not flagged is a no-op.
- `true` is refused with a 422, and nothing is written (the audit stays open), when:
  - the verdict is not `verified`; or
  - admin book requests for this list are still pending (the same `pending_submissions` the finish
    already computes), naming their ids.
- `AdminUpdate`'s refusal message points to `finish_list_audit` with `rows_match_source: true`.
- Prompt (`config/mcp/books/prompts/list_audit.md.erb`): replace "It is never set back to false" and
  "never set `items_need_revision` back to false" with the new rule. When every row now matches the source
  (you fixed them all, or an earlier flag no longer applies), finish with `rows_match_source: true` and say
  in the note that the rows match. Never pass it while anything is left unfixed: keep the flag and say what
  remains.
- OpenAPI: the property on `AdminListAuditFinishRequest`, plus the finish operation's description and
  `x-mcp` description.
- Docs: `docs/features/list-audits.md`, under "Who clears it".

## Calls made by Claude (Shane can override)

- The parameter name `rows_match_source`.
- The refusals: not `verified`, or pending requests. An `unverifiable` audit could not check the rows, and
  a pending request means a row may still change.
- The six lists flagged today are not swept. Shane unticks them in the form, or the next audit of each
  clears them.

## Left to the builder

Test layout, following the existing `finish_test.rb` and `list_audits_controller_test.rb`.
