# Book match review without a person in the loop

Date: 2026-12-14 · Size: small change · Status: awaiting Shane's approval

## Intent

Shane is moving review work from himself to agents (the admin MCP server plus local research agents).
Three things in the books pipeline still assume a person:

1. **Every book created by an AI "none of these" is flagged**, whatever the AI's confidence. The
   Goodreads import (`ResolveEdition#resolve`, `resolve_edition.rb:74`) and user book requests
   (`ProcessSubmission#settle`, `process_submission.rb:137`) both force `needs_review: true`. The rest
   of the finder flags only medium, low and fallback decisions (`finder_base.rb:373`). This reverses
   the 2026-10-03 Goodreads import design's "always flagged" rule, on Shane's say-so (2026-12-14).
2. **The match-decisions Copy prompt covers only author-side decisions** (Wikidata link, VIAF link,
   author). Book-match decisions are listable through the API (`entity: book`) but the prompt never
   mentions them, so an agent told "do the next 500" finishes the ~57 author-side decisions and stops.
3. **Each finished member Goodreads import waits for an admin to approve it** before its provisional
   books are promoted and enriched.

Measured in production on 2026-12-14: 9,324 pending book-match decisions. Of these, 6,766 are AI matches
to an existing book at medium confidence (6,507 from Goodreads editions), 1,779 are AI creates at medium
confidence, and 660 are AI creates at high confidence (643 from book requests, 17 from Goodreads imports).
There are no finished member imports waiting for approval.

## Goals

- An AI create at high confidence is no longer flagged, in both places, and the 660 already flagged are
  unflagged once.
- The Copy prompt tells an agent how to work book-match decisions, with live counts.
- A finished member import is approved automatically.

## Non-goals

- A tool that moves a wrongly matched Goodreads edition (and the shelf entries and reviews members
  imported through it) onto the right book. The agent records such cases instead; their number
  decides whether the tool is worth building.
- Legacy-replay imports and their approval.
- Changing which decisions the finder itself flags.

## Approaches

1. **Unflag confident creates, teach the prompt, auto-approve (chosen).** Small, uses tools that exist,
   and makes the size of the remaining problem (wrong matches) measurable.
2. **Also build the move-edition tool now.** Rejected for this round: its size is unknown until we know
   how often the AI picks the wrong existing book.
3. **Unflag everything from the Goodreads replay.** Rejected: 6,766 medium-confidence matches are exactly
   the ones worth a second look, and an agent can now give it.

## Design

### Flagging rule

In `ResolveEdition#resolve` and `ProcessSubmission#settle`, an AI "none of these" sets `needs_review`
only when the decision's confidence is medium or low, the same test as `finder_base.rb:373`. One shared
predicate, not two copies. Comments that say "always flagged" are updated.
`ProcessSubmission#keep_flag` keeps working for a decision that is flagged.

### One-time unflag

A rake task, dry run unless `APPLY=1`: pending decisions with finder `DataImporters::Books::Book::Finder`,
outcome unmatched, decided_by ai, confidence high → `needs_review: false`. Never set `reviewed_at`
(the 2026-12-05 queue-cleanup rule: unflagging is not reviewing). It prints counts by subject type.

### Copy prompt

`Services::AgentPrompts` and `config/mcp/books/prompts/match_decisions.md.erb` gain book-match counts
(pending matched and pending unmatched) and a fourth kind:

- **Book match, unmatched (a new book was created):** look for an existing book that is the same work
  (search_admin_books, find_by_identifier with the query's ISBN or Goodreads id, get_admin_book). If one
  exists, merge the new book into it with merge_book (dry run, then the merge), then review confirmed with
  the surviving book id in the note. Otherwise review confirmed.
- **Book match, matched to an existing book:** check the book is the same work (title, authors, year;
  another edition or a translation of the same work counts as the same work). If right, review confirmed.
  If wrong, review rejected with a note naming the correct book id, or "not in the catalogue", and change
  nothing else: there is no tool yet to move the edition.

The opening line says four kinds, and the agent is told to work the oldest first.

### Automatic approval

When a member import finishes complete (where `RunImport#notify` runs), it is approved with
`Services::Books::GoodreadsImports::Approve` and no reviewer. A failed approval is logged and leaves the
import pending for the admin page, and never fails the import. The admin email still goes out.
`config.x.goodreads_imports.auto_approve` (default true) turns it off.

## Rollout

Merge and deploy, run the unflag task's dry run, then `APPLY=1`. Then run the Copy prompt.

## Left to the builder

The rake task's name; where the shared flag predicate lives; whether the Copy prompt splits book counts
by subject; whether a rejected verdict on a book decision already has side effects (RejectedRecords) and,
if so, documenting them in the prompt.
