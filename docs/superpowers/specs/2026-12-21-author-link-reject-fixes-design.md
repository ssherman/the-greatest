# Author link rejects: stop sweeping VIAF, add an undo, tighten the match-decisions prompt

2026-12-21 · Status: draft, awaiting approval

## Why

On 2026-12-21 Codex worked the books match-decisions queue through the admin MCP and cleared it (340
decisions; report in `match-decisions-2026-12-21.md` at the project root, not committed). Three things
went wrong, and all three are about what happens around a link reject:

1. **Rejecting a wrong Wikidata link removed a right VIAF link, and nothing could put it back.** Jack
   Cheng (55571), Rachael Smith (68169) and Bob Anderson (48440). Codex rejected the Wikidata links
   578466, 580854 and 590107, and `RejectExternalLink` also rejected the VIAF decisions 578465, 580853
   and 577897, because each VIAF cluster names the rejected item as its own Wikidata link. Codex's
   attempts to add the VIAF ids back returned 422: `Identifiers::AdminWrite` refuses any id a rejected
   decision selected for that author, and authors have no restore (books do:
   `restore_book_identifier_rejection`).
2. **Three decisions were handed to a person** (577708, 577995, 578304) via `skip_match_decision`,
   which the prompt allows for a mixed record the agent cannot fully split. Standing rule: the agent
   decides; nothing is parked for Shane (he will not out-research a max-effort agent).
3. **A duplicate book was left unmerged** (Melissa Swift, 256445 and 256452, same ISBN 9781119895275).
   Decision 580645 created 256445 from book submission 1883 under the working title "You Wouldn't Run a
   Machine This Way". 256452, "Work Here Now", the published title, was created *after* it. The prompt
   only allows merging into a DIFFERENT, **older** book, so Codex left both.

### What production shows about failure 1

In all three, the VIAF record was the right person and the Wikidata item was wrong, and the Wikidata
link was *reached through* the VIAF record:

| Author | VIAF record (kept by us, right) | Wikidata item (rejected, wrong) | How the Wikidata link was made |
|---|---|---|---|
| Jack Cheng | 96148570591924311557, "Jack Cheng, 1983-", matching title *See You in the Cosmos* | Q57693740, a Hong Kong orthopaedic researcher | VIAF cluster names Q57693740; our VIAF run stamped it; Wikidata step found it as `held_id` |
| Rachael Smith | 259145542785296641750, "Rachael Smith, 1985-", comics artist, both titles match | Q7279083, labelled an Australian actress but carrying the artist's VIAF, ISNI and LCNAF | `held_id` + `id_bridge` |
| Bob Anderson | 101844225, "Bob. Anderson 1945-", matching *Stretching* | Q4931662, "Bob Anderson (runner)", carrying the *Stretching* author's VIAF, ISNI and LCNAF | `id_bridge` from the VIAF id, rated `certain` |

So a Wikidata link that came from the VIAF record and turns out wrong is evidence the Wikidata item (or
VIAF's pointer to it) is wrong, not that the VIAF record is. The Wikidata-to-VIAF sweep assumes the
opposite. It was added in increment 5 of the author importer design
(`2026-09-27-books-author-importer-design.md` §12 amendment) on the principle "a reject is about the
person". That principle holds for the other direction, and this design keeps it there.

The VIAF decision 577897 had also just been confirmed by Codex; the sweep overrode a reviewed verdict.

## Goals

- Rejecting a Wikidata link never touches the author's VIAF link.
- An author link reject can be undone, one decision at a time, by an agent through the MCP and by an
  admin on the audit page. Then use it to put back the three VIAF links above.
- The match-decisions Copy prompt stops handing mixed-record decisions to a person, and lets a
  new-book merge catch a duplicate created after the new book.

## Non-goals

- The 16 VIAF fallback decisions (failed OpenAI calls, 2026-11-30 to 12-04) that `clear_decision_queue`
  planned re-runs for on 12-05 but that never produced a newer decision. That is a separate bug hunt,
  done after this.
- Undoing the swept-in decisions as a group. The undo restores the one decision named.
- Any change to the VIAF-to-Wikidata sweep, to `RevertFacts`, or to what a reject removes.
- Removing `skip_match_decision`. It stays for failures no tool can fix.
- Changing how the Wikidata resolver uses VIAF's pointer (`held_id`, `id_bridge`). Worth a look later.

## Anti-goals

- An undo that brings back a link while leaving it banned in `RejectedRecords`, so the next enrichment
  run strips it again.
- An undo that silently replaces a link the author holds now. One Wikidata id and one VIAF id per
  author stays the rule.
- Anything that adds a review queue or a "held for a person" outcome.

## Approaches considered

- **A. Spare only reviewed VIAF links from the sweep.** Rejected after reading production: Jack Cheng's
  and Rachael Smith's VIAF decisions were high-confidence and never in the review queue, so A saves only
  Bob Anderson.
- **B. Keep the sweep, add only the undo.** Every wrong sweep then costs a second call to repair, and
  the data says the sweep is usually the wrong call when the Wikidata link came through VIAF.
- **C. Drop the Wikidata-to-VIAF sweep and add the undo (chosen).** When both links name the same wrong
  person, the VIAF link survives until someone rejects it on its own; the prompt tells the agent to
  check it after every Wikidata reject. The undo covers mistakes in either direction.
- Considered and dropped: sweep the VIAF link only when its evidence has no `matching_titles`. All
  three cases had matching titles, and VIAF AI picks almost always do, so this is C with extra rules.

Shane picked C with the undo, 2026-12-21.

## Design

### 1. Stop the Wikidata-to-VIAF sweep

In `Services::Books::Authors::RejectExternalLink#targets`, a Wikidata reject returns only the Wikidata
decisions (`wikidata_decisions_for`, siblings and redirects as now). Remove `viaf_decisions_linked_to`.
The VIAF-to-Wikidata direction (`stamped_qids`) is unchanged.

Update with it: the class header comment, the "Reject link" confirm text in
`app/views/admin/match_decisions_base/_actions.html.erb` (it says "any linked Wikidata or VIAF decision
for the same person is rejected with it"), the `reject_link` description in
`config/api/v1/admin_openapi.yaml`, `docs/features/books-author-enrichment.md` § "Rejecting a link",
and a dated amendment note in the 2026-09-27 importer design pointing here. The two tests in
`test/lib/services/books/authors/reject_external_link_test.rb` that assert the sweep (lines ~147, ~244)
become tests that the VIAF decision and its identifier are left alone.

Banned-id behaviour is unchanged and still needed: after a Wikidata reject the kept VIAF cluster still
names the rejected QID, and `FactSheet#stamp` already refuses to put a rejected id back.

### 2. Undo an author link reject

A new service, `Services::Books::Authors::RestoreExternalLink.call(decision:, user:)`, Result pattern.

**Refuses** (no change made) when:
- the decision's finder is not Wikidata or VIAF (`RejectedRecords::FINDERS`), or it is not `matched`,
  or it has no `external_key`;
- it is not `verdict_rejected`;
- the subject is no longer a `Books::Author`;
- the author already holds an identifier of that type: "The author holds VIAF X: remove it first";
- another author holds that exact id: "VIAF X belongs to author N".

**Does**, in one transaction with the decision locked:
- sets the decision's verdict to `confirmed` and calls `review!` with the note
  "Link restored. Earlier note: …" (same shape `mark_rejected` uses);
- for a Wikidata decision, also flips every sibling the reject would have swept now (same key, or the
  same item through `redirected_from`) back to `confirmed`, so `RejectedRecords` no longer bans any id
  of that item. For a VIAF decision, the same-key siblings only. It does not touch decisions of the
  other finder: restoring a VIAF link does not restore a Wikidata link it once swept in;
- adds the identifier with source `admin` (so `ResolveWikidata/ResolveViaf#held_stage` treats it as
  authoritative, as an admin add does);
- plans a forced enrichment re-run the way `RejectExternalLink` does
  (`Workflows::Books::AuthorEnrichment.start(..., options: {refresh: true}, supersede: true)`).
  The re-run re-derives the facts and AI description the reject reverted; nothing is replayed from the
  ledger.

Returns `data: {decisions: [restored decisions], identifier: Identifier}`.

Lifting the ban has to happen before the identifier is added (`AdminWrite` refuses a banned id) and
before the re-run reads `RejectedRecords`. Both are inside the same transaction, so order the writes
that way.

**Surfaces:**
- API: `POST /api/v1/admin/match_decisions/:id/restore_link`, in `MatchDecisionsController`, same
  scope and policy gate as `reject_link` (`books:admin:merge`, `AuthorPolicy#destroy?`). Takes an
  optional `note`, appended like `reject_link`'s. Takes no `lease_token`: a rejected decision is
  reviewed and out of the queue, so no lease can hold it. 409 when the decision is not rejected; 422
  for the other refusals, with the detail. Response mirrors `reject_link`: the decision, the restored
  decision ids, the identifier.
- MCP: `restore_match_decision_link`, generated from the OpenAPI entry like the other admin tools.
  Description says what it puts back, that it re-runs enrichment, and the "remove the other link
  first" refusal.
- Admin audit page: a "Restore link" button on a rejected, matched Wikidata/VIAF decision, shown to
  the same users who see "Reject link", with a confirm.

### 3. Prompt changes (`config/mcp/books/prompts/match_decisions.md.erb`, `_split_author_rule.md.erb`, `config/mcp/books/admin_usage.md`)

- **Wikidata reject.** After `reject_match_decision_link` on a Wikidata link, check the author's VIAF
  link on its own (`get_author_identifiers`, then the VIAF decision): it is no longer rejected with it.
  Reject it separately if it is the same wrong person. Split rule step 3 already names "Wikidata or
  VIAF link"; make it say to reject each one that belongs to the person leaving.
- **Undo.** If you rejected a link by mistake, `restore_match_decision_link` puts it back. Restore
  only what you have shown is this author.
- **No skip for a mixed record.** Replace "If you cannot place some of the books … skip" with: judge
  the link against the person who keeps the record (most of its books, per split rule step 2), make
  the moves you can verify, confirm or reject the link, and name the books you could not place in the
  note. Narrow the closing skip paragraph to failures no tool can make (for example a needed edition
  move) and say a disputed identity is decided, not skipped.
- **When the split rule says stop** (another agent holds the link decision, or under 20 minutes of
  lease are left): leave the decision unreviewed and do not skip it; it returns to the queue when the
  lease lapses. *(Builder's call, settled here. The existing "three lapses hand it to a person" rule
  in `WorkQueue` is unchanged; out of scope.)*
- **New-book merge.** "Look for a DIFFERENT, older book" becomes "a DIFFERENT book", older or newer.
  Which one survives follows split rule step 5 (the English edition; otherwise the better title,
  identifiers, lists and rank), so the prompt has one survivor rule, not two. Note the surviving id and
  check its first_published_year after the merge, as step 5 says. *(Settled here: the decision's own
  record may be the one deleted; the decision is still reviewed confirmed with the survivor in the
  note.)* The matched-book branch is unchanged.
- **Wording that becomes false.** "Permanent" / "cannot be undone" for `reject_match_decision_link` in
  `admin_openapi.yaml` (~line 1127), `admin_usage.md` (line 35) and `match_decisions.md.erb` (line 16)
  now point at the restore tool; the prompt's tool list (line 3) gains `restore_match_decision_link`.

`test/lib/services/agent_prompts_test.rb` covers the prompt render; update its expectations.

### 4. Repair the three production links

After deploy, an agent (or Shane) calls `restore_match_decision_link` for 578465 (Jack Cheng), 580853
(Rachael Smith) and 577897 (Bob Anderson). On 2026-12-21 none of the three authors held any identifier,
so the "holds VIAF X" refusal should not fire; if it does, the detail says which. Add this as a launch-todo-style step in the PR description, not in code.

Failures 2 and 3 were repaired by hand on 2026-12-21, so no step is needed for them:
- Melissa Swift: 256445 merged into 256452 ("Work Here Now", 2022), no warnings.
- 577708 (Adam Fisher), 577995 (Dale Young) and 578304 (Richard Roberts): each VIAF link was the
  wrong person (a mixed cluster; poet C. Dale Young; theologian 1874-1945), rejected with a note,
  books left unsplit. They are reviewed now, so the queue no longer counts them as waiting for a person.

## Constraints

- Authorization for restore matches reject: it writes an identifier that drives enrichment.
- A failing restore changes nothing (single transaction; dispatch waits for commit, as the reject does).
- Tests: service tests for each refusal and each effect (verdicts, sibling flip, ban lifted, identifier
  source, re-run planned), controller tests for status codes, the MCP catalog test for the new tool,
  and a Playwright E2E for the "Restore link" button (the reject button has one to copy).
- `bundle exec standardrb` and `bin/rails test` green; no annotation changes expected (no migration).

## Left to the builder

- Naming inside the service, and whether sibling-finding is shared with `RejectExternalLink` by
  extraction or duplicated (prefer extraction if it stays readable). Note `wikidata_decisions_for` and
  `same_record` drop rejected decisions from their pool, so restore needs the pool passed in.
- Whether restore is reached through a `FinderRegistry` field (as `reject_service` is) or called
  directly.
- Exact wording of the prompt edits and the button confirm, within the meaning above.
- Where the button sits on the audit page.
