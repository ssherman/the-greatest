# Moving the remaining agent queues onto the shared work queue

Date: 2026-12-16. Status: approved by Shane 2026-12-16.

## Intent

Shane hands admin queues to AI agents: he copies a prompt from an admin page into Codex or Claude
Code, and the agent works the queue through the admin MCP server. Since 2026-12-05 there is a shared
engine for this, `Services::WorkQueue` (`docs/features/work-queue.md`): an agent claims a batch, nobody
else gets those rows while it holds them, and a row nobody can settle leaves the queue. Reader
corrections and unapproved lists use it. Shane asked for the other queues to use it too.

What bothers him most is match decisions. Nothing records that an agent looked at a decision and could
not settle it, so every run researches the same ones again: 30 of the 33 decisions left unsettled on
2026-12-15 had also been skipped on 2026-12-14. He wants those saved as troublesome, not retried.

About 25 of those 33 were not unsolvable. Our author record mixes two or more people with the same
name (our Elizabeth Wilson is both the author of *The Sphinx in the City* and a cellist who wrote a
Shostakovich biography), so no single Wikidata or VIAF link is right. The agents worked out who is who
and had the tools to fix it, but the prompt does not say they may.

## Goals

1. Match decisions and duplicates are claimed through the shared engine, so parallel agents never hold
   the same row.
2. A row an agent cannot settle goes to "Needs a person" with the agent's reason, is not handed out
   again, and can be put back with one click.
3. On a match decision whose author record mixes several people, the agent splits the record itself.
4. The enrichment queue and book submissions use the shared claim code instead of their own copies,
   with no change an agent or Shane would notice.

## Non-goals

- **List audits.** They have their own claiming, built on the audit history, already safe for parallel
  agents. Nothing was waiting in the dev copy of 2026-12-15.
- **Goodreads repair verdicts** (match, author and row-move reviews). Nothing was waiting in that copy
  either, and only the old-site Goodreads repair adds rows.
- **Series cleanup.** It is a prompt to browse series, with no per-row queue to claim from.
- Finding mixed author records that no decision has surfaced.
- An undo for author splits.
- A lock on an author across queues. A duplicates agent and a match decisions agent could in principle
  split the same author at once. Both queues rarely hold the same author, so the split rule starts by
  reading the author afresh instead.
- Music, games and movies agent tools. The admin MCP server is books only.

## Anti-goals

- An agent being handed a row that a previous agent already gave up on.
- Two match decisions agents splitting the same author at once.
- A pile of "Needs a person" rows that an agent could have settled.
- Any change to what an enrichment or book submission agent sees.

## Approaches

- **A. Each queue keeps its own table and uses the shared claim code (picked by Shane).** Match
  decisions and duplicates get the claim columns and two tools each; enrichment and submissions already
  have the columns. Cost: four more agent tools (the admin catalogue has 109).
- **B. One new table every queue feeds.** One claim tool and one skip tool for everything. Rejected:
  more than a dozen places flag, clear or close a match decision today, and each would have to keep a
  second table in step. Corrections and lists would need rebuilding.
- **C. Make them enrichment queue types.** Ruled out: there an agent submits an answer and the server
  applies it, while these queues end in merges and edits the agent makes itself.

Also decided by Shane: unsettled match decisions are saved under "Needs a person" (not closed in
place), and the agent splits mixed authors itself (not handed to a person).

## Delivery

Four pull requests, each deployable alone, in this order: match decisions, duplicates, enrichment, book
submissions. The first two change how agent runs behave. The last two are cleanup.

## Design

### Rules both new queues share

**Columns** on `match_decisions` and `duplicate_candidates`: `lease_token`, `lease_expires_at`,
`claimed_by_id` (nulls when the user is deleted), `claims` (default 0), `needs_human_at`, and
`needs_human_reason`. The reason has its own column so that it survives a return to the queue, where it
tells the next agent what was already tried, and a later review note does not overwrite it.

**Giving up.** A row claimed 3 times without an answer gets `needs_human_at` and the reason "abandoned
by agents", as lists do.

**Who may write.** These decisions and pairs are also acted on outside a queue run: the duplicates
prompt tells an agent to undo a wrong link on a decision it never claimed, and Shane asks agents to fix
single rows. So the rule differs slightly from corrections:

| The row, when an API write arrives | Token needed |
|---|---|
| Held: still open, and under a live lease | Yes, the matching one; otherwise 409 |
| Not held: never claimed, the lease has run out, or the row is closed | No. But a token that is sent must match, so a row someone else has since claimed is a 409 |

A late answer therefore still counts when nobody else has taken the row. The admin page never needs a
token. This rule is added to the shared `Lease` module beside the strict one; corrections, lists and
submissions keep the strict one. `lease_token` is an optional field on the existing write tools.

**Status codes.** A row held by someone else, or already closed for the action asked, is a 409 ("drop it
and move on"). The second kind is a 422 today and changes, so that every queue answers the same way.
"Closed for the action" means exactly what it means now, action by action:

- `review_match_decision`: already reviewed.
- `reject_match_decision_link`: already rejected. It keeps working on a link that was confirmed, or
  never flagged at all, because that is how an agent undoes a wrong link it meets elsewhere.
- merging or dismissing a pair: the pair is no longer pending.

A 422 stays "refused for the reason given", including "this pair changed, get it again". Prompts already
pasted into a running agent do not mention the 409, so its text says what happened and to move on.

**Skip** needs a reason of 1 to 1,000 characters, clears the lease and sets the two needs-a-person
columns. It follows the same token rule. A row already waiting for a person, or closed, is a 409.

**Closing a row** does not have to touch its lease. Rows are closed by about a dozen bulk updates across
the importers, and none of them changes: "held" and "waiting for a person" both require the row to be
open, so a lease or a `needs_human_at` left on a closed row means nothing to the queue. Both stay as a
record of what agents could not settle.

**Return to queue** (an admin page button) clears `needs_human_at` and the claim count and keeps the
reason.

**When a waiting row changes.** A merge elsewhere can point a waiting pair at a different record. That is
a new question, so the pair goes back to the queue with the reason and the claim count cleared. Anything
else (the same pair raised again with more evidence, a decision flagged again) leaves it with the person.

**Existing list tools** (`list_match_decisions`, `list_duplicate_candidates`) stay for browsing. Their
default "pending" view leaves out rows that need a person, so an old pasted prompt that lists instead of
claiming also stops retrying them. A new filter value shows them, and each row then carries its reason.

### 1. Match decisions

**What the queue hands out:** decisions the admin page calls "needs review" for the books finders
(verify runs excluded, as now), oldest first, except:

- those that need a person;
- Wikidata and VIAF decisions whose AI call failed (decided by fallback). Research cannot settle them;
  the author's link step has to run again. `books:authors:clear_decision_queue` does that;
- decisions to create a new record whose record does not exist yet (a Goodreads edition still waiting
  for its page). These become claimable when the record appears.

**Tools.** `claim_match_decisions` (`limit` 1 to 25, default 10; optional `entity`, the same values as
the list tool, to work one kind) and `skip_match_decision` (`reason`). `review_match_decision` and
`reject_match_decision_link` take the optional `lease_token`. `list_match_decisions` takes a `subject_id`, so an
agent splitting an author can find that author's link decisions (added 2026-12-16 after the final
review: nothing else could find them). A claim lasts one hour instead of 30
minutes, because splitting an author takes much longer than confirming a link.

Rejecting a link also rejects related decisions for the same author, which another agent may hold. That
is correct: the other agent's next call answers 409 and it moves on.

Two decisions for one author can be pending at once (its Wikidata link and its VIAF link), and two
agents splitting one author must not happen. A claim therefore leaves out a decision whose subject has
any other decision with an unexpired lease, open or closed. Counting closed ones matters: rejecting a
link closes that decision and re-runs the author's link step seconds later, which can flag a new decision
while the first agent is still moving books. A batch may hold both, since that is one agent. No author
had two pending decisions in the dev copy of 2026-12-15, so the brief overlap of two claims in the same
instant is accepted.

**The admin page.** The Review filter gets "Needs a person" with its count, beside "Needs review". In
that view each row shows the agent's reason. A decision's own page shows a "Needs a person" notice with
the reason and a **Return to queue** button, and says when an agent is holding it. All the current
actions (review, re-check, merge, reject) work on such a row.

```
Match Decisions                                             [Copy prompt]
Entity [All v]  Outcome [All v]  ...  Review [Needs a person (8) v]  [Filter]

When              Query                     Outcome   Confidence  Review
2026-11-30 14:02  Wikidata link Anton Long  matched   medium      needs a person
                  Researchers dispute whether Anton Long was David Myatt ...
```

Music and games share this page code. They have no agent queue, so they do not get the new filter.

**The Copy prompt** (`match_decisions.md.erb`) changes from "list and page through" to the loop the
other queues use: claim, get, research, act or skip, claim again until a claim returns nothing and
`remaining` is 0. Its counts are what the queue would hand out, plus how many wait for a person. The
bullets about leaving failed lookups and null records alone go, because those rows no longer arrive.

It gains the split rule, moved out of `duplicates.md.erb` into a partial both prompts share, so the two
cannot drift. The partial keeps everything the duplicates version says today, including what to do when
`create_admin_author` answers 409 and how to check a new author created without a Wikidata id. Its steps:

1. Read the author and its books afresh, and work out from each book who wrote it.
2. The existing record stays with the person who has most of its books. On a tie it stays with the
   person the link is right for.
3. If the record's link belongs to someone else, reject it first with `reject_match_decision_link`. The
   order matters: `create_admin_author` refuses a Wikidata id that another author still holds.
4. For each other person, find their own record with `search_admin_authors`, or create one with
   `create_admin_author`, passing their Wikidata id when it can be found. Add them to each of their
   books, then remove the old credit. Remove alternate names and legacy identifiers that belong to them
   from the old record.
5. Name every book moved in the decision's note, with the author ids it moved from and to. There is no
   undo button, so the note is the trail for putting one back. When the link is rejected first (step 3),
   the moves planned in step 1 go in that call's note, because a closed decision takes no second note.

What differs stays in each prompt. In match decisions, a link that is right for the remaining person is
confirmed at the end, a rejected one gets the right identifier if it is known, and if some books cannot
be placed the agent changes nothing and skips, naming them. In duplicates, the pair is dismissed as
different people, as today.

Skip is for what is left: a person whose identity is disputed, a book that cannot be placed, a fix no
tool can make.

### 2. Duplicates

**What the queue hands out:** the pending pairs the admin page shows (pairs naming a book the Goodreads
re-import is emptying stay hidden), oldest first, except those that need a person.

**Tools.** `claim_duplicate_candidates` (`limit`, optional `item_type`) and `skip_duplicate_candidate`
(`reason`). `merge_duplicate_candidate` (dry runs too) and `dismiss_duplicate_candidate` take the
optional `lease_token`. A claim lasts one hour here too, because author pairs can also end in a split.

**Merges elsewhere.** Merging one record already re-points other pending pairs at the survivor, or drops
them. A held pair keeps its lease when that happens, and the existing check that the ids are still the
ones the agent judged stays. The agent gets a 422, reads the pair again and carries on.

**The prompt** gets the claim loop. Its rule does not change: decide every pair, and dismiss a pair that
cannot be shown to be the same work. Skip is only for a pair the tools cannot act on (a merge that keeps
being refused, say).

**The admin page** gets a "Needs a person" tab beside Pending, with the reason on each pair and
**Return to queue**. Music and games do not get the tab.

**Added 2026-12-16, after the first match decisions run** (approved by Shane the same day). That run split
29 author records and moved 36 book credits, all correct. It showed four gaps:

- *Notes on a rejected link.* The link is rejected before the new author exists, so the note cannot give an
  author id. It names the person and their Wikidata id instead.
- *A second copy.* Moving a book can put it beside another copy of itself under the right author. After a
  move the agent looks for one and merges it when it is the same work.
- *Translators credited as authors.* `book_authors` knows only author and editor. The agent removes a
  translator's author credit, only when the real author is credited on the book, and notes it as
  "translator: author N, book M". A later task fills `books_credits`, which has a translator role and no rows.
- *Two unclear steps in the split rule.* Which link decision to reject when an author has several, and what
  to do when another agent holds the new author's decision after the books have moved.

Skip, giving up and return to queue are one piece of shared code used by match decisions and duplicates,
not a copy in each.

### 3. Enrichment

`Services::EnrichmentQueue::Claim` becomes a definition handed to the shared claim: rows of one kind
that are pending or claimed, by priority then id, counted in `attempts`, with the current closing rules
(abandoned after 3, deleted record, gap already filled).

The shared engine needs one addition: a definition may name extra columns to set when a row is claimed,
because enrichment rows also carry `status: claimed`.

Only the claim moves. Submit, Skip and the paid worker keep their own checks, because their rules are
tied to the row's status and to the repeat-submit behaviour. They already accept a late answer that
nobody re-claimed, and that stays. Tools, responses, limits, prompts and the admin page do not change.

### 4. Book submissions

The claim becomes a definition on the shared engine (reviewable rows, oldest first, given up on as
`needs_human`). `BookSubmissions::Lease` drops what it copied (result helpers, token and expiry checks,
the guarded write, the valid-text check) in favour of the shared module, and keeps what is its own: the
acting reviewer, the closing columns, the source-URL rules and the refusal of admin-requested rows. It
keeps the strict token rule. Tools, responses and prompts do not change, apart from the wording of one
409 message ("this item" for "this submission").

## Constraints

- The migrations only add columns, on a database music and games are live on. `match_decisions` has
  about 576,000 rows, so no step may hold a long lock on it.
- A merged pull request deploys. Each one must work with prompts already pasted into a running agent;
  the optional `lease_token` is what makes that true for the first two.
- The existing enrichment and submissions tests are the proof that parts 3 and 4 change nothing. Only
  tests of removed internals, and the one message above, may change.

## Tests and docs

- Shared engine: the new token rule, and the extra claim columns.
- Each new queue: what is and is not handed out, two claims never sharing a row, giving up, skip,
  return to queue, and each write tool with a right, wrong, missing and late token.
- API contract, MCP catalogue and prompt tests, as the corrections and lists queues have.
- Playwright: the needs-a-person view and Return to queue on both pages, and the Copy prompt buttons.
- Docs: `work-queue.md` (every queue on it, the second token rule, and which queues stay off it and
  why), `mcp-server.md`, `enrichment-queue.md`, `import-finder.md`, the manifest, the MCP usage text.

## Rollout

1. ~~After the match decisions deploy, run `bin/rails books:authors:clear_decision_queue`.~~ Wrong, found
   2026-12-16: the 16 failed VIAF lookups were already queued by the 2026-12-05 clean-up and wait their
   turn in the VIAF line, around 2027-03-22. There is nothing to run.
2. Copy the new prompt and run it. The decisions left from 2026-12-15 are handed out once more. Expect
   about 25 to end in a split and the rest, around eight, to land in "Needs a person".
3. Read the notes on the first few splits before letting a long run go.

## Left to the builder

Class and column layout beyond the names above, index choices, how the lock on `match_decisions` is
kept short, exact tool and prompt wording, response field names (following the corrections and lists
tools), and how the enrichment callers read the shared engine's error shape.
