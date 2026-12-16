# Match Decisions Agent Queue Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Agents claim match decisions from the shared work queue, hand over the ones they cannot settle (never to be handed out again), and split author records that mix several people.

**Architecture:** `match_decisions` gets the claim columns and becomes the third queue on `Services::WorkQueue`. New services live in `app/lib/services/match_decisions/`; the shared `Lease` module gains a second token rule for rows that may also be acted on outside the queue. New MCP tools come from new operations in `config/api/v1/admin_openapi.yaml`.

**Tech Stack:** Rails 8.1, Minitest 6 + fixtures + Mocha, PostgreSQL, ERB prompts, DaisyUI 5, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-16-agent-queues-shared-core-design.md`. This plan covers "Rules both new queues share" (for match decisions) and "1. Match decisions". Duplicates, enrichment and book submissions are later PRs with their own plans. The one duplicates change here: its prompt renders the shared split rule.

## Global Constraints

- Rails commands run from `web-app/`. Lint: `bundle exec standardrb`. Never run brakeman. Never commit to `main`; do not push or open a PR without Shane's word.
- The dev database is shared and not disposable: the migrations only add. Run `bin/rails db:migrate` (annotaterb runs itself); never set `ANNOTATERB_SKIP_ON_DB_TASKS`. Keep only annotation lines for columns in this branch's `schema.rb`.
- `match_decisions` holds about 576,000 rows on a database music and games are live on. No step holds a long lock: the index is built concurrently and the foreign key is added unvalidated, then validated. A migration that raises takes all four sites down, so the non-transactional one must be safe to run again.
- Claim: `limit` 1 to 25, default 10. A claim lasts **1 hour**. A row claimed 3 times without an answer is given up on with the reason `abandoned by agents`, verbatim.
- The label is "Needs a person". The API and filter value is `needs_human`.
- Inside `Services::` and `Api::V1::Admin::Books`, root-anchor models: `::MatchDecision`, `::Books::Author`.
- Services return the `Services::WorkQueue::Lease` Result. `:conflict` is a 409, `:invalid` a 422, a field of the wrong type a 400.
- Controller tests assert behaviour, never HTML or copy. Minitest 6: `assert_nil`. A clean run prints no new warnings.

## Review Focus

1. **A stale token on a permanent action.** An agent whose hour ran out, and whose decision another agent has since claimed, calls `reject_match_decision_link`: 409, and the author's identifier is still there. Test in Task 2.
2. **An old pasted prompt that sends no token.** It must work on a decision nobody holds and get a 409 on one another agent holds. Test in Task 2.
3. **A new decision flagged mid-split.** Rejecting a link re-runs the author's link step within seconds. A decision it flags for the same author must not go to a second agent while the first one's hour lasts, even though the first decision is already closed. Test in Task 1.
4. **A waiting decision that closes another way** (an admin reviews it, a newer run supersedes it) must leave "Needs a person" and its count, and Return to queue on it must change nothing. Tests in Tasks 1 and 3.
5. **A reason containing markup.** An agent quotes a web page into the reason: the admin pages must show it as text. Test in Task 3.

## Before Task 1

- [ ] Merge `origin/main` into the branch (it moved to `42d4cc01b` after this branch was cut).
- [ ] Copy the five gitignored files from the main checkout: `.env`, `web-app/.env`, `web-app/config/master.key`, `web-app/e2e/.env`, `web-app/node_modules`. The shell's Node is 24.11.1 and `.node-version` says 24.22.0, so run yarn and E2E through `mise exec --`.
- [ ] `bin/rails test test/lib/services/work_queue test/lib/services/match_decisions` passes before any change.

---

### Task 1: The columns and the queue

**Files:**
- Create (generator): `web-app/db/migrate/<ts>_add_agent_queue_to_match_decisions.rb`, `web-app/db/migrate/<ts>_index_match_decisions_claimed_by.rb`
- Modify: `web-app/app/models/match_decision.rb`, `web-app/app/models/user.rb:89`
- Modify: `web-app/app/lib/services/work_queue/lease.rb`, `web-app/app/lib/services/work_queue/claim.rb`
- Create: `web-app/app/lib/services/match_decisions/queue.rb`
- Test: `web-app/test/lib/services/match_decisions/queue_test.rb`, `web-app/test/models/match_decision_test.rb`, `web-app/test/models/user_test.rb`, `web-app/test/controllers/admin/users_controller_test.rb`

**Interfaces:**
- Produces columns on `match_decisions`: `lease_token` string, `lease_expires_at` datetime, `claimed_by_id` bigint (FK users, `on_delete: :nullify`), `claims` integer default 0 not null, `needs_human_at` datetime, `needs_human_reason` text.
- Produces on `MatchDecision`: `belongs_to :claimed_by`; `awaiting_review? -> Boolean` (`needs_review` and not reviewed); `held? -> Boolean` (`awaiting_review?` and the lease is in the future); `needs_person? -> Boolean` (`awaiting_review?` and `needs_human_at` set); scope `needing_a_person`. The existing scope `needing_review` does not change: importers and the clean-up task rely on it.
- Produces `Services::WorkQueue::Lease.unleased(relation) -> relation` (no lease, or a lapsed one), used by `WorkQueue::Claim` in place of its private copy.
- Produces `Services::MatchDecisions::Queue`:
  - `ABANDONED = "abandoned by agents"`, `LEASE = 1.hour`
  - `.claimable(domain) -> relation`, `.waiting(domain) -> relation` (claimable and unleased), `.needing_a_person(domain) -> relation`
  - `.claim(user:, domain:, limit: 10, entity: nil) -> Lease::Result`, data `{items:, lease_token:, lease_expires_at:, remaining:}`; `entity` is a registry label such as `"viaf-link"`
  - `.return_to_queue(decision) -> Boolean` (false when the decision is not waiting for a person)

- [ ] **Step 1: Write the migrations**

The first is an ordinary transactional migration: five `add_column`s, `add_column :match_decisions, :claimed_by_id, :bigint`, and `add_foreign_key :match_decisions, :users, column: :claimed_by_id, on_delete: :nullify, validate: false`. The second uses `disable_ddl_transaction!`, `add_index :match_decisions, :claimed_by_id, algorithm: :concurrently, if_not_exists: true`, then `validate_foreign_key :match_decisions, column: :claimed_by_id`; `down` removes the index only. A failed concurrent build leaves an invalid index that `if_not_exists` would accept, so drop it first with `remove_index ..., if_exists: true, algorithm: :concurrently`.

Run: `bin/rails db:migrate`, then `RAILS_ENV=test bin/rails db:migrate` and `RAILS_ENV=test bin/rails db:migrate:redo STEP=2`. Expected: all succeed, and the annotation diff touches only match decision files (model, fixture, test). Redo only on this checkout's own test database: in the shared dev database the newest migration may belong to another branch.

- [ ] **Step 2: Write the failing queue tests**

Helper in the test file:

```ruby
def link(author: books_authors(:tolstoy), **attrs)
  MatchDecision.create!({finder: "Services::Books::Authors::ResolveWikidata", subject: author, outcome: :matched,
    confidence: :medium, decided_by: :ai, needs_review: true}.merge(attrs))
end
def claimed_ids(**options) = Queue.claim(user: @admin, domain: :books, limit: 25, **options).data[:items].map(&:id)
```

Tests (each starts from `MatchDecision.update_all(needs_review: false)` so fixtures do not interfere):

- `claims pending books decisions oldest first for an hour`: two links (different authors, created 2 and 1 days ago) come back in that order under one token; `lease_expires_at` is within 5 seconds of `1.hour.from_now`; `claims` is 1 and `claimed_by` the admin. A pending `DataImporters::Music::Album::Finder` decision is not returned.
- `never hands out what an agent cannot settle`: not claimed, one assertion each: `verify: true`; `reviewed_at` set; `needs_human_at` set; a link with `outcome: :unmatched, decided_by: :fallback`; a book-finder decision with `outcome: :unmatched, record: nil`. The same book-finder decision with `record: books_books(:got)` is claimed.
- `a fallback that created a book is still handed out`: book finder, `outcome: :unmatched, decided_by: :fallback, record: books_books(:got)` is claimed.
- `entity narrows the claim and what remains`: with one Wikidata and one VIAF link on different authors, `entity: "viaf-link"` returns the VIAF one and `remaining` is 0.
- `one author is never worked by two agents`: an author's first link is claimed (`limit: 1`); a second link for that author is then created; another claim returns nothing. Review the first with `review!(by: @admin)`: another claim still returns nothing. Set its `lease_expires_at` to `1.minute.ago`: the second is now claimed.
- `one claim may hold both decisions of an author`: both come back together.
- `gives up after 3 claims`: `claims: 3` and a lapsed lease; a claim leaves it with `needs_human_at` set, `needs_human_reason` `"abandoned by agents"`, and no lease.
- `return_to_queue puts a waiting decision back with its reason`: returns true; `needs_human_at` nil, `claims` 0, `needs_human_reason` unchanged; it can be claimed.
- `return_to_queue leaves a closed decision alone`: waiting, then reviewed; returns false and attributes are unchanged.
- `a waiting decision that closes another way stops waiting`: `needing_a_person(:books)` includes it, and no longer does after `review!`, or (a second row) after `update!(needs_review: false)`.

Model tests: `held?` is false for a reviewed decision with a live lease and for a lapsed lease, true for an open one with a live lease. User tests: follow `user_test.rb:301-316` and the submission case at `users_controller_test.rb:116`: deleting a user who claimed a decision succeeds and clears `claimed_by_id`.

- [ ] **Step 3: Run them to see them fail**

Run: `bin/rails test test/lib/services/match_decisions/queue_test.rb test/models`
Expected: FAIL, `uninitialized constant Services::MatchDecisions::Queue` and missing methods.

- [ ] **Step 4: Implement**

`User`: `has_many :claimed_match_decisions, class_name: "MatchDecision", foreign_key: :claimed_by_id, dependent: :nullify, inverse_of: :claimed_by`.

`claimable(domain)`, where `links` is the finders of the domain's `FinderRegistry` entries that are `external_link?`:

```ruby
::MatchDecision.needing_review.where(verify: false, needs_human_at: nil, finder: finders)
  .where.not("match_decisions.finder IN (?) AND match_decisions.decided_by = ?", links, fallback)
  .where.not("match_decisions.finder NOT IN (?) AND match_decisions.outcome = ? AND match_decisions.record_id IS NULL", links, unmatched)
  .where(<<~SQL.squish, now: Time.current)
    NOT EXISTS (SELECT 1 FROM match_decisions held
      WHERE held.subject_type = match_decisions.subject_type AND held.subject_id = match_decisions.subject_id
        AND held.id <> match_decisions.id AND held.lease_expires_at > :now)
  SQL
```

Books is the only domain with link finders; an empty `links` makes `NOT IN (NULL)` null, so a domain without them must not lose rows (use `links.presence || [""]`). Comment why closed rows count in the `NOT EXISTS`. `WorkQueue::Claim` re-reads the rows it hands out in one query, in claim order, instead of one `reload` each. Definition: order `[:created_at, :id]`, `lease_duration: LEASE`, `give_up` as the spec says. `entity` becomes the core's `scope`.

- [ ] **Step 5: Run the tests**

Run: `bin/rails test test/lib/services/match_decisions test/lib/services/work_queue test/lib/services/lists/intake test/lib/services/corrections test/models/match_decision_test.rb test/models/user_test.rb test/controllers/admin/users_controller_test.rb && bundle exec standardrb`
Expected: PASS, no offenses.

- [ ] **Step 6: Commit**

`git commit -m "Match decisions: the third queue on the shared work-queue core"` (include migrations, `schema.rb` and annotations).

---

### Task 2: Handing over, and the agent's tools

**Files:**
- Modify: `web-app/app/lib/services/work_queue/lease.rb`, `web-app/app/lib/services/match_decisions/filter.rb`
- Create: `web-app/app/lib/services/match_decisions/skip.rb`
- Modify: `web-app/app/controllers/api/v1/admin/books/match_decisions_controller.rb`, `web-app/app/lib/api/v1/admin/books/match_decision_resource.rb`, `web-app/config/routes.rb:790-793`, `web-app/config/api/v1/admin_openapi.yaml`
- Test: `test/lib/services/work_queue/lease_test.rb`, `test/lib/services/match_decisions/{skip,filter}_test.rb`, `test/controllers/api/v1/admin/books/match_decisions_controller_test.rb`, `test/integration/api/v1/admin_contract_coverage_test.rb`, and the tool-count pins: `test/lib/mcp/admin_catalog_test.rb`, `test/lib/mcp/tool_directory_test.rb`, `test/controllers/api/mcp_admin_controller_test.rb`, `test/controllers/api/v1/admin/openapi_controller_test.rb`

**Interfaces:**
- Consumes: Task 1's `Queue`, `MatchDecision#held?`, `#awaiting_review?`, `#needs_person?`.
- Produces `Services::WorkQueue::Lease.holder_failure(row, token, via, held:) -> nil | Result(:conflict)`.
- Produces `Services::MatchDecisions::Skip.call(decision:, user:, reason:, lease_token: nil, via: "api") -> Lease::Result`, data the reloaded decision.
- Produces `Filter::REVIEWED = %w[pending needs_human reviewed all]`: `pending` leaves out decisions that need a person, `needs_human` is `needing_a_person`.
- Produces `POST /api/v1/admin/match_decisions/claims` (`claim_match_decisions`), `POST /api/v1/admin/match_decisions/:id/skip` (`skip_match_decision`), and optional `lease_token` on `review` and `reject_link`.

- [ ] **Step 1: Write the failing service tests**

`holder_failure`, with `Row = Struct.new(:lease_token, :lease_expires_at)`:

| via | row token | token sent | held | Result |
|---|---|---|---|---|
| admin_ui | `"a"` | nil | true | nil |
| api | `"a"` | `"a"` | true | nil |
| api | `"a"` | `"a"` | false | nil (a late answer) |
| api | `"a"` | `"b"` | true | conflict |
| api | `"a"` | `"b"` | false | conflict |
| api | nil | `"b"` | false | conflict |
| api | `"a"` | nil | true | conflict |
| api | `"a"` | nil | false | nil |

Skip: with the right token, `needs_human_at` is set, the reason stored, the lease cleared, and `reviewed_at` stays nil; a late matching token works; another agent's live lease is a conflict and changes nothing; a decision already waiting, reviewed, or never flagged is a conflict; a blank reason and one of 1,001 characters are `:invalid`. State and lease are judged before the reason.

Filter: a waiting decision is not in `{}`, is the only one in `{reviewed: "needs_human"}`, and is in `{reviewed: "all"}`.

- [ ] **Step 2: Run, see them fail, implement**

Run: `bin/rails test test/lib/services/work_queue test/lib/services/match_decisions`

Conflict messages (an old pasted prompt knows nothing of 409s, so they carry the instruction):
- token mismatch: `"the lease token does not match this item, so it is no longer yours: drop it and move on (if you never claimed it, send no lease_token)"`
- held by someone else: `"another worker holds this item until <iso8601>: drop it and move on"`

`Skip` locks the row in a transaction, as `Services::Corrections::Skip` does. Expected after: PASS.

- [ ] **Step 3: Write the failing API tests**

- `claim leases decisions and conforms`: 200, `meta` has the three keys, rows have `needs_human_at` and `needs_human_reason`; a second claim returns empty `data`, a null token and `remaining` 0.
- `claim takes an entity`; `claim refuses` limit 0, 26 and `"5"`, and `entity: "album"`, with 400; a read token is 403; a user without a books write role is 403.
- `claim costs the same queries for 2 decisions as for 8` (preload `record`, `subject`, `reviewed_by`).
- `skip hands the decision over`: 200; then it is in `list({reviewed: "needs_human"})` with its reason, and not in `list`. Blank reason 422, `reason: 5` is 400, unknown id 404, music decision 404.
- `review needs the token of a decision someone holds`: no token 409, wrong token 409, nothing changed; right token 200.
- `review without a token works on a decision nobody holds`, and on one whose lease has lapsed.
- `review with a lapsed token`: 200 while the token is still on the row; 409 once another claim replaced it.
- `reject_link on a decision another agent holds removes nothing`: with a stale token and with none, 409, and the author still holds `Q7243`.
- `reject_link still works on a confirmed link and on one never flagged`: both 200.
- Change the two existing 422 expectations to 409: reviewing a reviewed decision, rejecting a rejected link. "Rejected on a matched link" stays 422.

- [ ] **Step 4: Implement the controller, resource, routes and document**

Scopes: `claim` and `skip` are `books:admin:write`. Order of checks in `review`, inside the existing row lock: already reviewed (409), `holder_failure` (409), the matched-link refusal (422). In `reject_link`, check `verdict_rejected?` and `holder_failure` before calling the service, which is unchanged. `lease_token` is read with `text_param!(:lease_token, required: false, max_length: 100)`. `claim` and `skip` log with `event=api_admin_match_decision_claim` / `_skip`, following `corrections_controller.rb:157`.

Resource: add `needs_human_at` and `needs_human_reason` after `review`.

OpenAPI, copying the shape of `claimCorrections` (line 1476) and `skipCorrection` (line 1696): operations `claimMatchDecisions` and `skipMatchDecision`; schemas `AdminMatchDecisionClaim`, `AdminMatchDecisionClaimRequest` (`limit`, `entity`), `MatchDecisionSkipRequest` (`reason` required, `lease_token` optional); `lease_token` on the two request schemas; a 409 on `review` and `reject_link`; `needs_human` in the `reviewed` enum; the two new required, nullable fields on `AdminMatchDecision`. Every decision tool's description says what a 409 means. `claim_match_decisions` says the queue is done only when `data` is empty and `meta.remaining` is 0. `needs_human_reason` is described as: why an earlier agent could not settle it, kept after a return to the queue.

- [ ] **Step 5: Update the pins**

The admin catalogue goes from 109 to **111**: both tools join the expected names and `WRITE_TOOLS`, both paths join the OpenAPI path list, neither is destructive. Add contract-coverage entries for every status of the two new operations and the two new 409s; `review`'s 422 entry moves to `{verdict: "rejected"}` on `link_decision`. Add a catalogue test that the claim, skip, review and reject descriptions each mention `lease_token` and what a 409 means.

- [ ] **Step 6: Run and commit**

Run: `bin/rails test test/lib/services test/lib/mcp test/lib/api test/controllers/api test/integration/api && bundle exec standardrb`
Expected: PASS, no offenses. Commit: `"Match decisions: claim and skip tools, and a lease check on every write"`.

---

### Task 3: The admin page

**Files:**
- Modify: `web-app/app/controllers/admin/match_decisions_base_controller.rb`, `web-app/app/views/admin/match_decisions_base/{index,show}.html.erb`, `web-app/config/routes.rb:1060` (books block only)
- Modify: `web-app/lib/tasks/e2e.rake` (`import_finder_seed`)
- Test: `web-app/test/controllers/admin/books/match_decisions_controller_test.rb`, `web-app/test/controllers/admin/music/match_decisions_controller_test.rb`, `web-app/test/lib/tasks/e2e_import_finder_rake_test.rb`, `web-app/e2e/tests/books/admin/import-finder-audit.spec.ts`

**Interfaces:**
- Consumes: `Filter` value `needs_human`, `Queue.needing_a_person(domain)`, `Queue.return_to_queue(decision)`, `MatchDecision#held?`, `#needs_person?`.
- Produces: `POST /admin/match_decisions/:id/return_to_queue`, named `return_to_queue_admin_books_match_decision`.

- [ ] **Step 1: Write the failing controller tests**

- `reviewed=needs_human lists only waiting decisions`, and the default list leaves them out.
- `return_to_queue puts it back`: redirects to the decision, `needs_human_at` nil. On a decision that is not waiting: redirects with an alert, attributes unchanged. A books viewer cannot do it.
- `a reason with markup is shown as text`: reason `"<script>alert(1)</script>"`; index and show succeed and neither body contains that raw string.
- `review, re-check and reject are still offered on a waiting decision`: `review` on one succeeds and it leaves the `needs_human` list.
- `an open decision an agent holds renders` with a claimer and without one (`claimed_by` nil).
- Music: the index renders, and no option with value `needs_human` is offered.

- [ ] **Step 2: Run, see them fail, implement**

- Index: the Review select gets `["Needs a person (N)", "needs_human"]` after "Needs review", only where the domain has an agent queue (`@agent_prompt` present). The "Reviewed via" filter applies only to `reviewed` and `all`. A waiting row shows a "needs a person" badge in place of "needs review", and the reason under the query line in an `[overflow-wrap:anywhere]` block.
- Show: the notice follows `show_component.html.erb:229-238` for lists: `data-testid="needs-human-badge"`, the reason, the date, and **Return to queue** (`data-testid="return-to-queue"`) for writers. A held decision shows "An agent is working on this until HH:MM".
- `return_to_queue` is a base-controller action behind `require_domain_write!`, routed only for books, as `reject` is.

Run: `bin/rails test test/controllers/admin`. Expected: PASS.

- [ ] **Step 3: E2E**

`import_finder_seed` must reset the six new columns on every run. With `E2E_NEEDS_HUMAN=1` it sets `needs_human_at` and the reason `"E2E: two people share this name"`; extend the rake test for both. Add this test first in `import-finder-audit.spec.ts`:

```ts
test("a decision an agent handed over shows its reason and goes back to the queue", async ({ page }) => {
  rails("e2e:import_finder_seed E2E_NEEDS_HUMAN=1");
  const row = page.locator(`[data-testid="decision-row"][data-decision-id="${decisionId}"]`);

  await page.goto("/admin/match_decisions");
  await expect(row).toHaveCount(0);
  await page.goto("/admin/match_decisions?reviewed=needs_human");
  await expect(row).toContainText("E2E: two people share this name");

  await row.getByRole("link").first().click();
  await page.getByTestId("return-to-queue").click();
  await expect(page.getByTestId("needs-human-badge")).toHaveCount(0);

  await page.goto("/admin/match_decisions");
  await expect(row).toBeVisible();
});
```

Before running it, confirm port 3000 belongs to this worktree (AGENTS.md, "Port 3000 is shared"); if another checkout holds it, stop and report. Then `yarn build:all`, `bin/rails server`, and `yarn test:e2e e2e/tests/books/admin/import-finder-audit.spec.ts`. Expected: PASS.

- [ ] **Step 4: Commit**

`"Match decisions page: Needs a person, and Return to queue"`.

---

### Task 4: The prompts

**Files:**
- Create: `web-app/config/mcp/books/prompts/_split_author_rule.md.erb`
- Modify: `web-app/config/mcp/books/prompts/match_decisions.md.erb`, `web-app/config/mcp/books/prompts/duplicates.md.erb:25`, `web-app/config/mcp/books/admin_usage.md:27-29`, `web-app/app/lib/services/agent_prompts.rb`
- Test: `web-app/test/lib/services/agent_prompts_test.rb`, `web-app/e2e/tests/books/admin/match-decisions-copy-prompt.spec.ts`

**Interfaces:**
- Consumes: `Queue.waiting(domain)`, `Queue.needing_a_person(domain)`; the tool names from Task 2.
- Produces: template locals `split_rule` (both prompts) and `needs_human` (match decisions). The existing count locals keep their names.

- [ ] **Step 1: Write the failing prompt tests**

- `match decisions counts what the queue would hand out`: creating a waiting, a leased, or a failed-lookup (`fallback` link) decision does not change any count, and the waiting one raises `needs_human` by 1.
- `match decisions works the queue by claiming`: includes `claim_match_decisions`, `skip_match_decision`, `meta.lease_token`, `one hour`, `409` and `meta.remaining is 0`; every tool it names exists in the admin catalogue.
- `both prompts carry the split rule`: each includes the rendered partial exactly once.
- `the split rule rejects the link before it creates the other author`: `reject_match_decision_link` comes before `create_admin_author` in the partial; it names `book_count` and says there is no undo.
- `each prompt says what to do with a book it cannot place`: match decisions says to change nothing and skip; duplicates says to dismiss.
- Replace the two tests about skipping failed lookups and null records (`agent_prompts_test.rb:69` and `:125`): neither instruction is in the prompt. In the count test at `:86`, give the author decision a record, since one that created nothing is no longer counted.

- [ ] **Step 2: Write the split rule**

`_split_author_rule.md.erb`, verbatim:

```
Splitting an author record that mixes two or more people with the same name (never merge it, split it):

  1. Read the record afresh with search_admin_authors and get_admin_author: someone may have split it already. Find its books with search_admin_books on its name and alternate names, keeping the ones that credit this author's id, until you have as many as its `book_count`. From a publisher or library page for each book, work out who wrote it. Plan every move before you change anything.
  2. The existing record stays with the person who has most of its books. On a tie it stays with the person its Wikidata link is right for.
  3. If the record's Wikidata or VIAF link belongs to someone who is leaving, reject it first with reject_match_decision_link (find the decision with list_match_decisions, entity wikidata-link or viaf-link and reviewed=all, if it is not the one you are working). create_admin_author refuses a Wikidata id another author still holds. Rejecting closes that decision, so put the planned moves in its note.
  4. For each person who is leaving, look for their own record with search_admin_authors and find_by_identifier. If there is none, look up their Wikidata id (a web search) and create one with create_admin_author, passing wikidata_qid whenever you can: that pins the author to that person and starts the enrichment at once. A 409 means the id already belongs to the author it names. That is probably the person you mean, so link the books to that author instead of creating another. If it names the record you are splitting, go back to step 3.
  5. On each of that person's books, add the right author with add_book_author, with the same role, position and credited_as as the old credit, check it is there, then remove the old credit with remove_book_author. On the old record, remove alternate names that belong to the other person with update_author, and legacy identifiers you have proved are theirs with remove_author_identifier.
  6. An author created without a Wikidata id is matched in the background after its first book. Finish other work, then read it with get_admin_author: birth or death years or alternate names that belong to the namesake mean it matched the wrong person. Find its Wikidata decision as in step 3, undo it with reject_match_decision_link, and fix the wrong years and names with update_author. If the new author and the namesake come up as a duplicate pair, dismiss the pair as namesakes with dismiss_duplicate_candidate.
  7. Write every move in the note as "author 456 to 789: books 123, 124" (a note holds 1,000 characters). There is no undo, and the note is how a wrong move gets put back.
```

- [ ] **Step 3: Rewrite `match_decisions.md.erb`**

Keep the matched-link, author-match and book-match bullets, the notes paragraph, the house rules and the closing report as they are now, with these changes:

- Opening: "You are working the match decisions queue ...", the five counts with their current wording, then "<%= needs_human %> more wait for a person because an earlier agent could not settle them; you are not given those." Keep "Work through all four kinds."
- A numbered loop in the shape of `corrections.md.erb`'s: claim (25 at most, 10 by default, one hour, `entity` to work one kind); get each one, reading `needs_human_reason` first when it is set, because it says what an earlier agent already tried; send `meta.lease_token` with review_match_decision, reject_match_decision_link and skip_match_decision, and no other tool; claim again until `data` is empty and meta.remaining is 0.
- "On a decision you did not claim, such as a new author's link you check after a split, send no lease_token."
- Leases: 409 drop it, 404 gone, 422 read the reason, as in `corrections.md.erb`.
- Delete the "unmatched link" bullet, and the null-`record` sentences in the new-book bullet.
- New bullet: a link on a record that mixes several people is not a reason to skip. Split the record, then confirm the link if it is the remaining person's; if you rejected it, add the right identifier with add_author_identifier when you know it. If you cannot place some of the books, change nothing and skip, naming them.
- Skip: "skip_match_decision takes a decision out of this queue for good and hands it to a person. Use it only after you have researched it: a person whose identity is disputed, a book you cannot place, a fix no tool can make. Say in the reason what you checked and what would settle it."

- [ ] **Step 4: Duplicates prompt, usage text, locals**

In `duplicates.md.erb`, the "Same name, different people" bullet becomes: never merge; split them by the rule below; if you cannot place a book, leave it where it is and dismiss the pair with a note naming it. The partial follows the author-pair rules. In `admin_usage.md`, "Match decisions and identifiers" opens with the claim, the hour, `lease_token`, skip, and what a 409 means. `AgentPrompts#call` passes `split_rule`; `decision_counts` reads `Queue.waiting` grouped by finder and outcome in one query.

- [ ] **Step 5: Run and commit**

Run: `bin/rails test test/lib/services/agent_prompts_test.rb test/lib/mcp && bundle exec standardrb`. Expected: PASS. Add `claim_match_decisions` and `skip_match_decision` to the Copy prompt E2E spec and run it (same port check). Commit: `"Match decisions prompt: claim, split mixed authors, hand over the rest"`.

---

### Task 5: Docs and the full check

**Files:**
- Modify: `docs/features/work-queue.md`, `docs/features/mcp-server.md` (lines 67 and 206-225), `docs/features/import-finder.md` (lines 190-232, 266-270), `docs/manifest.yml` (work queue entry), `docs/launch-todo.md` (section 4)

- [ ] **Step 1: Docs**

- `work-queue.md`: match decisions as the third queue; the second token rule with the spec's table and which queues use it; which queues stay off the core and why (list audits, repair verdicts, series); duplicates, enrichment and submissions still to move.
- `mcp-server.md`: the two tools, optional `lease_token`, the 409s, 111 tools.
- `import-finder.md`: the "Needs a person" filter, Return to queue, and that the queue leaves out failed lookups and decisions whose record does not exist yet.
- `launch-todo.md`, section 4, a new numbered step at the end: after this deploys, `bin/rails books:authors:clear_decision_queue` (dry run), then `APPLY=1`, to re-run the 16 failed VIAF lookups; then Copy prompt on `/admin/match_decisions`, and read the notes on the first few splits before a long run.

- [ ] **Step 2: Full verification**

Run: `bin/rails db:test:prepare test`, `bin/rails test:system`, `CI=1 bin/rails zeitwerk:check`, `bundle exec standardrb`, and the two E2E specs. Expected: all pass, with no new warning lines. Report real counts.

- [ ] **Step 3: Commit**

`"Docs: match decisions on the shared work queue"`. Do not push.
