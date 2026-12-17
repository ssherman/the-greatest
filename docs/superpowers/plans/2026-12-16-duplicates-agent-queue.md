# Duplicates Agent Queue Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Agents claim duplicate pairs from the shared work queue and hand over the ones the tools refuse to act on, and both queue prompts learn what the first match decisions run taught us.

**Architecture:** `duplicate_candidates` gets the claim columns and becomes the fourth queue on `Services::WorkQueue`. The "needs a person" life cycle (skip, give up, return to queue), which match decisions own today, moves into `Services::WorkQueue::Handover` and a model concern that both queues use. New MCP tools come from new operations in `config/api/v1/admin_openapi.yaml`.

**Tech Stack:** Rails 8.1, Minitest 6 + fixtures + Mocha, PostgreSQL, ERB prompts, DaisyUI 5, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-16-agent-queues-shared-core-design.md`: "Rules both new queues share" and "2. Duplicates", including its 2026-12-16 additions. Enrichment and book submissions are later PRs.

**The pattern to follow everywhere:** match decisions, shipped in PR #638. `Services::MatchDecisions::Queue`, its API controller, admin page, prompt, tests and OpenAPI operations are the model for each piece below.

## Global Constraints

- Rails commands run from `web-app/`. Lint: `bundle exec standardrb`. Never run brakeman. Never commit to `main`; do not push or open a PR without Shane's word.
- The dev database is shared and not disposable: the migration only adds. Run `bin/rails db:migrate` (annotaterb runs itself); never set `ANNOTATERB_SKIP_ON_DB_TASKS`; never roll back or redo in development. The shared database carries other branches' migrations (`20261216193219`, `20261216204656`): strip every trace of them from `schema.rb` and the annotations.
- Claim: `limit` 1 to 25, default 10. A claim lasts **1 hour**. A pair claimed 3 times without an answer is given up on with the reason `abandoned by agents`, verbatim, on a new line after an earlier reason.
- The label is "Needs a person". The API and tab value is `needs_human`.
- Who may write through the API: a held pair (pending, under a live lease) needs the matching token, otherwise 409. One that is not held needs none, but a token that is sent must match. The admin page never needs a token.
- A pair that is already merged or dismissed is a 409. "This pair changed" stays a 422. Every 409's text says what happened and to move on.
- Music and games share the page and the mergers. They have no agent queue, so nothing changes for them.
- Root-anchor models inside `Services::` and `Api::V1::Admin::Books`. Services return the `Services::WorkQueue::Lease` Result: `:conflict` is a 409, `:invalid` a 422, a field of the wrong type a 400.
- Controller tests assert behaviour, never copy. Minitest 6: `assert_nil`. A clean run prints no new warnings.

## Review Focus

1. **A stale token on a merge.** An agent whose hour ran out, on a pair another agent has since claimed, calls `merge_duplicate_candidate`: 409, and both books still exist. The same for a dry run. Test in Task 3.
2. **A pair that changes under a waiting reason.** A merge elsewhere points a waiting pair at another record: it must come back to the queue without the old reason, and a held pair must keep its holder. Test in Task 2.
3. **An old pasted prompt that sends no token** works on a pair nobody holds and gets a 409 on one another agent holds. Test in Task 3.
4. **Match decisions behave exactly as before** after their code moves into the shared module. Their existing tests prove it; only the skip message's wording may change. Task 1.
5. **A pair that is both waiting and being rebuilt** is counted once and shown on one tab. Test in Task 4.

---

### Task 1: One home for "needs a person"

**Files:**
- Create: `web-app/app/lib/services/work_queue/handover.rb`, `web-app/app/models/concerns/agent_queued.rb`
- Modify: `web-app/app/lib/services/match_decisions/queue.rb`, `web-app/app/models/match_decision.rb`, `web-app/app/controllers/api/v1/admin/books/match_decisions_controller.rb` (the skip action)
- Delete: `web-app/app/lib/services/match_decisions/skip.rb`
- Test: create `web-app/test/lib/services/work_queue/handover_test.rb`; delete `web-app/test/lib/services/match_decisions/skip_test.rb` once its cases have moved

**Interfaces:**
- Produces concern `AgentQueued`: `belongs_to :claimed_by` (User, optional), scope `needing_a_person`, `held?`, `needs_person?`. The including model defines the scope `queue_open` and the method `queue_open?`. `MatchDecision`: `queue_open` is `needing_review`, `queue_open?` is `awaiting_review?` (both old names stay).
- Produces `Services::WorkQueue::Handover`:
  - `ABANDONED = "abandoned by agents"`
  - `.skip(row:, reason:, lease_token: nil, via: "api") -> Lease::Result`, data the reloaded row
  - `.give_up(model, ids) -> void`
  - `.return_to_queue(row) -> Boolean`
- `Services::MatchDecisions::Queue` keeps every public method and its `ABANDONED`; its give-up and return now call `Handover`.

- [ ] **Step 1: Move the tests**

Every case of `match_decisions/skip_test.rb` becomes a `Handover.skip` case on the same match decision, with the same assertions. Add, on a match decision: `give_up` sets `needs_human_at`, clears `lease_expires_at`, keeps `lease_token`, writes `abandoned by agents` alone or on a new line after an earlier reason; `return_to_queue` returns true and keeps the reason, false for a closed or not-waiting row.

Run: `bin/rails test test/lib/services/work_queue/handover_test.rb`. Expected: FAIL, `uninitialized constant Services::WorkQueue::Handover`.

- [ ] **Step 2: Move the code**

`skip` locks `row`, then judges state (`queue_open?` and not `needs_person?`), the lease (`Lease.holder_failure`), the reason (`Lease.note_failure`). Its state message: `"only an open item can be skipped; this one is closed or already waits for a person: drop it and move on"`. Carry the comments that explain why the token stays after a give-up and why the order of checks matters. The API's skip action calls `Handover.skip`.

- [ ] **Step 3: Run and commit**

Run: `bin/rails test test/lib/services/work_queue test/lib/services/match_decisions test/models/match_decision_test.rb test/controllers/api/v1/admin/books/match_decisions_controller_test.rb test/controllers/admin/books/match_decisions_controller_test.rb && bundle exec standardrb`. Expected: PASS. The only existing assertion that may change is the skip message's wording. Commit: `"Work queue: one home for skip, give up and return to queue"`.

---

### Task 2: Duplicate pairs join the queue

**Files:**
- Create (generator): `web-app/db/migrate/<ts>_add_agent_queue_to_duplicate_candidates.rb`
- Create: `web-app/app/lib/services/duplicate_candidates/queue.rb`
- Modify: `web-app/app/models/duplicate_candidate.rb`, `web-app/app/models/user.rb`, `web-app/app/lib/services/duplicate_candidates/record_merge.rb`
- Test: `web-app/test/lib/services/duplicate_candidates/{queue,record_merge}_test.rb`, `web-app/test/models/user_test.rb`, `web-app/test/controllers/admin/users_controller_test.rb`

**Interfaces:**
- Consumes: `AgentQueued`, `Handover`, `Lease.unleased`.
- Produces columns on `duplicate_candidates`: `lease_token`, `lease_expires_at`, `claimed_by_id` (FK users, `on_delete: :nullify`, indexed), `claims` (default 0, not null), `needs_human_at`, `needs_human_reason` text. The table has about 5,200 rows, so one ordinary migration is enough.
- Produces on `DuplicateCandidate`: `include AgentQueued`, `queue_open` is `pending`. `User has_many :claimed_duplicate_candidates, dependent: :nullify`.
- Produces `Services::DuplicateCandidates::Queue`: `LEASE = 1.hour`, `.claimable(domain)`, `.waiting(domain)`, `.needing_a_person(domain)`, `.claim(user:, domain:, limit: 10, item_type: nil)` (`item_type` a class name such as `"Books::Author"`), `.return_to_queue(pair) -> Boolean`.

- [ ] **Step 1: Write the failing tests**

- `claims pending books pairs oldest first for an hour`; a games pair is never returned.
- `never hands out`: a merged pair, a dismissed pair, one that needs a person, and one naming a book being rebuilt (`books_repair_verdicts` row as in `being_rebuilt_test.rb`).
- `item_type narrows the claim and what remains`.
- `gives up after 3 claims` and `return_to_queue keeps the reason`.
- `record_merge`: a waiting pair re-pointed by a merge has `needs_human_at` and `needs_human_reason` nil and `claims` 0; a held pair re-pointed by a merge keeps `lease_token`, `lease_expires_at` and `claimed_by_id`.
- Deleting a user who claimed a pair succeeds and clears `claimed_by_id`.

Run: `bin/rails test test/lib/services/duplicate_candidates test/models/user_test.rb`. Expected: FAIL.

- [ ] **Step 2: Implement**

`claimable` is `BeingRebuilt.exclude` over pending pairs of the domain's `FinderRegistry` models with `needs_human_at` nil. Order `[:created_at, :id]`. `RecordMerge#rekey_pending_pairs` clears `needs_human_at`, `needs_human_reason` and `claims` on every pair it re-points, because the pair is now a different question, and leaves the lease alone.

- [ ] **Step 3: Run and commit**

Run: `RAILS_ENV=test bin/rails db:migrate`, then `bin/rails test test/lib/services/duplicate_candidates test/lib/services/work_queue test/models test/lib/books test/lib/games/game test/lib/music test/controllers/admin/users_controller_test.rb && bundle exec standardrb`. Expected: PASS; the diff holds no other branch's columns. Commit: `"Duplicate pairs: the fourth queue on the shared work-queue core"`.

---

### Task 3: The agent's tools

**Files:**
- Create: `web-app/app/controllers/api/v1/admin/books/leased_queue.rb`
- Modify: `web-app/app/controllers/api/v1/admin/books/{duplicate_candidates,match_decisions}_controller.rb`, `web-app/app/lib/api/v1/admin/books/duplicate_candidate_resource.rb`, `web-app/config/routes.rb`, `web-app/config/api/v1/admin_openapi.yaml`
- Test: `test/controllers/api/v1/admin/books/duplicate_candidates_controller_test.rb`, `test/integration/api/v1/admin_contract_coverage_test.rb`, and the tool-count pins as in PR #638 (`admin_catalog_test.rb`, `tool_directory_test.rb`, `mcp_admin_controller_test.rb`, `openapi_controller_test.rb`)

**Interfaces:**
- Produces concern `LeasedQueue` (root `::Api::V1::Admin::Books::LeasedQueue`), moved out of the match decisions controller unchanged: `lease_token_param`, `claim_limit`, `skip_reason_param`, `render_failure(result)`. Both controllers include it.
- Produces `POST /api/v1/admin/duplicate_candidates/claims` (`claim_duplicate_candidates`: `limit`, `item_type` book or author) and `POST /api/v1/admin/duplicate_candidates/:id/skip` (`skip_duplicate_candidate`: `reason`, optional `lease_token`), both `books:admin:write`; optional `lease_token` on `merge` and `dismiss`.
- `list_duplicate_candidates`: `status` also accepts `needs_human`; the default `pending` leaves waiting pairs out. Each row gains `needs_human_at` and `needs_human_reason`.

- [ ] **Step 1: Write the failing tests**

- Claim: 200 and conforms; a second claim gets nothing; `item_type`; limits 0, 26, `"5"` and an unknown `item_type` are 400; a read token and a user without a books role are 403; the same number of queries for 2 pairs as for 8.
- Skip: 200, then listed under `status: "needs_human"` with its reason and not under the default; blank reason 422; `reason: 5` 400; unknown id 404; games pair 404.
- Merge and dismiss on a pair another agent holds: with a stale token and with none, 409 and nothing changed (both books exist, the pair is pending), dry run included. With the right token, 200. With no token on an unheld pair, 200. With a lapsed token nobody replaced, 200.
- Merge or dismiss a closed pair: 409 (today 422). Ids that are not the pair's: still 422, also on a held pair with the right token.

- [ ] **Step 2: Implement**

Order of checks in both writes: no longer pending (409, `"Pair N is already merged: drop it and move on."` or `"... already dismissed ..."`), `holder_failure` (409), ids that are not the pair's (422). `dismiss` runs them and its update under `pair.lock!`. `merge` cannot hold a lock, because the mergers refuse to run inside a transaction, so it checks first and then merges; say so in a comment. Claim renders rows through `PairRecords`, as `index` does. OpenAPI and descriptions follow the match decision operations; each tool's 409 sentence names its own closed state, and the claim says the queue is done only when `data` is empty and `meta.remaining` is 0.

- [ ] **Step 3: Pins, run, commit**

The admin catalogue goes from 111 to **113**; neither tool is destructive. Coverage entries for every status of the new operations and the new 409s.

Run: `bin/rails test test/lib/services test/lib/mcp test/lib/api test/controllers/api test/integration/api && bundle exec standardrb`. Expected: PASS. Commit: `"Duplicate pairs: claim and skip tools, and a lease check on every write"`.

---

### Task 4: The admin page

**Files:**
- Modify: `web-app/app/controllers/admin/duplicate_candidates_base_controller.rb`, `web-app/app/views/admin/duplicate_candidates_base/{index,_pair}.html.erb`, `web-app/config/routes.rb` (books block only), `web-app/lib/tasks/e2e.rake`
- Test: `web-app/test/controllers/admin/{books,music,games}/duplicate_candidates_controller_test.rb`, `web-app/test/lib/tasks/e2e_import_finder_rake_test.rb`, `web-app/e2e/tests/books/admin/import-finder-audit.spec.ts`

- [ ] **Step 1: Write the failing tests**

- `status=needs_human` lists only waiting pairs; the default tab and its count leave them out.
- A pair both waiting and being rebuilt shows under "Needs a person" only, and is not in the hidden count.
- `return_to_queue` puts a pair back and returns to the URL the form named (`return_to`, as dismiss does); on a pair that is not waiting it alerts and changes nothing; a viewer cannot do it.
- A reason with `<script>` is shown as text. Merge and dismiss are still offered on a waiting pair. A held pair renders with and without a claimer.
- Music and games: no `needs_human` tab, no return route.

- [ ] **Step 2: Implement**

The tab "Needs a person" (`data-testid="status-tab-needs_human"`) sits after Pending where `@agent_prompt` is present. In `_pair`: the reason with `data-testid="needs-human-reason"` and **Return to queue** (`data-testid="return-to-queue"`, writers only, and only where the route exists); the held notice, worded and formatted as on the match decision page. Reasons wrap with `[overflow-wrap:anywhere]`.

- [ ] **Step 3: E2E**

`import_finder_seed` resets the pair's six new columns on every run; `E2E_PAIR_NEEDS_HUMAN=1` makes the pair wait with the reason `"E2E: the merge keeps being refused"`. Add a test before the existing duplicates one: the pair is missing from Pending, shows its reason under the new tab, and is back under Pending after Return to queue. Run the whole spec file against this worktree's own server (check port 3000 first, AGENTS.md).

- [ ] **Step 4: Run and commit**

Run: `bin/rails test test/controllers/admin test/lib/tasks test/lint && bundle exec standardrb`. Expected: PASS. Commit: `"Duplicates page: Needs a person, and Return to queue"`.

---

### Task 5: The prompts

**Files:**
- Create: `web-app/config/mcp/books/prompts/_translator_rule.md.erb`
- Modify: `web-app/config/mcp/books/prompts/{duplicates,match_decisions,_split_author_rule}.md.erb`, `web-app/config/mcp/books/admin_usage.md`, `web-app/app/lib/services/agent_prompts.rb`
- Test: `web-app/test/lib/services/agent_prompts_test.rb`, `web-app/e2e/tests/books/admin/duplicates-copy-prompt.spec.ts`

- [ ] **Step 1: Write the failing tests**

- The duplicates counts are what a claim would hand out, by type, and a waiting pair raises `needs_human`.
- The duplicates prompt names `claim_duplicate_candidates`, `skip_duplicate_candidate`, `meta.lease_token`, one hour, 409 and the stop condition; every tool it names exists.
- Both prompts render the split rule and the translator rule exactly once.
- The split rule: a rejected link's note names the person and Wikidata id; it looks for another copy after a move; step 6 has its own answer for a decision another agent holds.

- [ ] **Step 2: The split rule**

In `_split_author_rule.md.erb`, verbatim:

- Step 3, replace "find it with list_match_decisions, passing subject_id = the author's id, entity wikidata-link or viaf-link, and reviewed=all." with: "find it with list_match_decisions, passing subject_id = the author's id, entity wikidata-link or viaf-link, and reviewed=all. An author can have several: reject the matched one that is not rejected yet and links the id the record holds now (get_author_identifiers shows it)."
- Step 3, last sentence becomes: "Rejecting closes the decision, so put the planned moves in its note. The new author has no id yet, so name the person and their Wikidata id, for example "book 123 to a new Brian Nelson (Q4964871)"."
- Step 5, add at the end: "Then search the book's title with search_admin_books. If the right author already has another copy of the same work, merge the two with merge_book (a dry run first): keep the one with the better title, identifiers, lists and rank."
- Step 6, replace "Find its Wikidata decision as in step 3, undo it with reject_match_decision_link, and fix" with: "Find its Wikidata decision with list_match_decisions (subject_id = the new author's id, entity wikidata-link, reviewed=all), undo it with reject_match_decision_link, and fix". After that sentence add: "If another agent holds that decision, leave it to them: the books stay where you moved them."
- Step 7, after the example add: "List merged copies and removed translators there too."

Amended 2026-12-17 after the task's review: the wording of steps 3, 5 and 6 and of the translator rule below was tightened (which copy survives a merge, what is not the same work, the year check, a person with no record yet). The prompt files hold the final text.

- [ ] **Step 3: The translator rule**

`_translator_rule.md.erb`, verbatim, rendered as a bullet among both prompts' house rules, replacing match decisions' "A translator is not an author ..." bullet and following duplicates' "Translations of the same work are one book ..." bullet:

"A translator is not an author; don't link or merge on the strength of a translator's credit. When a book you are working on credits its translator as an author, and a publisher or library page confirms they translated it, take the credit off with remove_book_author, but only when the real author is credited on that book (add them first if they are missing). Our author credits have no translator role yet, so record each one as "translator: author 54227, book 118629" in the note and in your final report. Keep the translator's author record. Leave the credit alone when the translator is also an author or editor of the book."

- [ ] **Step 4: The duplicates prompt**

Rewrite the opening and the second paragraph into the claim loop that `match_decisions.md.erb` uses, keeping the counts' wording and every rule. `item_type` narrows a claim. Keep "Decide every pair: merge or dismiss", and add: "skip_duplicate_candidate hands a pair to a person and takes it out of the queue. Use it only when the tools will not let you act on a pair you have decided, such as a merge that keeps being refused, and say what was refused." Splits first in a batch, the 20-minute rule, and the "list every split's moves whether or not the note was accepted" line come over from match decisions. The sentence about `being_rebuilt` goes, because those pairs are never handed out. Update the duplicates section of `admin_usage.md`.

- [ ] **Step 5: Run and commit**

Run: `bin/rails test test/lib/services/agent_prompts_test.rb test/lib/mcp && bundle exec standardrb`, then the Copy prompt E2E spec. Render both prompts and read them top to bottom as an agent would. Commit: `"Prompts: claim duplicate pairs, and what the first split run taught us"`.

---

### Task 6: Docs and the full check

**Files:**
- Modify: `docs/features/work-queue.md`, `docs/features/mcp-server.md`, `docs/features/import-finder.md`, `docs/manifest.yml`, `docs/launch-todo.md`

- [ ] **Step 1: Docs**

- `work-queue.md`: duplicates as the fourth queue; `Handover` and `AgentQueued`; only enrichment and book submissions still to move.
- `mcp-server.md`: "The duplicate queue" (claim loop, two tools, `lease_token`, 409s), 113 tools.
- `import-finder.md`: the tab, Return to queue, and that a re-pointed pair goes back to the queue.
- `launch-todo.md`: step 39 says the clean-up command must be run; it must not (the 16 lookups wait in the VIAF line until about 2027-03-22). Mark the match decisions run done on 2026-12-16: 50 decisions, 29 splits, 36 moves checked. Step 13 (Duplicates) points at the Copy prompt on `/admin/duplicate_candidates`.

- [ ] **Step 2: Full verification**

Run: `bin/rails test`, `CI=1 bin/rails zeitwerk:check`, `bundle exec standardrb`, and the E2E specs `import-finder-audit`, `duplicates-copy-prompt`, `duplicates-rebuilding` and `match-decisions-copy-prompt`. Expected: all pass, no new warning lines. (`bin/rails test:system` is red on main: `set_rack_session`.) Report real counts.

- [ ] **Step 3: Commit**

`"Docs: duplicate pairs on the shared work queue"`. Do not push.
