# Launch todo audit (2026-12-08)

A docs-only change to `docs/launch-todo.md`. Approved in conversation with Shane on 2026-12-06/08.

## Why

The launch todo stopped matching production around 2026-11-26. Its banner still says the sync fix is not
deployed, section 2 still lists the Goodreads upload pause as not deployed, and finished steps sit in section 4
as open. Goodreads uploads on the old site are now paused, so the weekly loop still asks for a Goodreads load
and re-import pass that can no longer find anything. Shane ran the weekly list, hit a typo
(`books:titles:repair_note`) and two "stragglers" he could not place, and asked for an audit.

## Findings (read-only, production, 2026-12-05 to 12-09)

- Every rake task the doc names exists on `main`. The failure was a typo for `books:titles:repair_notes`.
- The `waiting 2` on the `user_list_items` line of `sync_report` is two list items on books still inside the
  sync's 24-hour delay, not Goodreads.
- The two stragglers are legacy imports #837 and #845. Legacy marked both complete; our loader marked both
  failed at the header check. #837 (user 70133) is a hand-made 85-row CSV with no Goodreads `Book Id`;
  legacy added 1 item from it, and the reader's 277 items match on both sides. #845 (user 71222) is a
  StoryGraph export of 1,887 books; legacy imported 1, which is here too. `finish_legacy` skips both
  (legacy says complete). Every legacy import (max 846, 2026-11-26) is loaded; none since the pause.
- Done since the doc's 2026-11-26 snapshot: the old-site pause, the sync fix, syncs (last 2026-12-05
  18:56 UTC), the second re-import pass (9 imports, applied 2026-11-27), its sample check, buy-link steps
  25 and 27 and step 28's switch, the match decision queue cleanup (step 29), the Discord check and MCP
  sign-in (Shane, 2026-12-06), the voter-count setting (100, exponent 1.5), and the guidance reload
  (Shane ran it 2026-12-09 after this was first written: `overwritten: [13, 18]`, nothing mismatched or
  missing).
- Not provable from the data: buy-link step 26 (the Amazon refresh makes the same rows) and step 28's
  page check.
- Still open: 11 `reimport_author` proposals, the re-import enrichment switch, the re-import gate (still
  on), WorldCat backfill (0 links), the categorize backfill (never started), penalty 13's public text,
  the cover steps 30-34 (sweep off).

## Goals

- Every status in section 2 matches production as checked, with the date.
- Nothing in the weekly loop asks for work that cannot happen while Goodreads uploads are paused.
- The two stragglers are recorded as closed, with the reason, so nobody hunts for them again.

## Non-goals

- No code change. StoryGraph import stays on `docs/todo.md` (Shane: "we do not support storygraph yet").
- No step run in production as part of this change.

## Approaches

1. **Edit in place, keep every step number (chosen).** A finished step becomes a one-line "Done (date),
   see section 6" stub in its slot; its detail moves to section 6. About 15 feature docs, rake task code and
   open PRs refer to section 4 step numbers, so numbers stay stable.
2. Full rewrite with renumbering. Rejected: breaks those references.
3. Status-only refresh (section 2 and the banner). Rejected: leaves the Goodreads steps in the weekly loop.

## The change

- Remove the top banner; restate the checked-on date.
- Section 2: refresh every row from the findings; Discord and MCP sign-in done on Shane's word; rows with no
  evidence stay "not recorded".
- Section 3: drop `goodreads_replay:load` and the 3.2 pass from the weekly loop; keep replay `apply` and
  `repair_ratings`; remove the "first run waits for the deploy" note on step 7. Section 3.2 stays as the
  procedure for a new legacy import, if one ever appears.
- Section 4: steps 1-4, 15, 16, 25-29 become done stubs. Step 7 (re-import gate off) becomes safe now.
  Step 8 notes the 2026-11-29 run (180 books, run `cda894f5`) with no record of the report being read.
  Step 12's sub-steps that only reload guidance collapse to one line; the open parts stay (penalty 13 text,
  list 32 re-audit, penalty 50 re-audits, not recorded).
- Section 5.1 step 4 (`finish_legacy`): note that #837 and #845 are not in its scope and why.
- Section 6: entries for what moved there, and the stragglers.

## Left to the builder

Wording, and how much of each finished step's detail section 6 keeps (enough to run it again).
