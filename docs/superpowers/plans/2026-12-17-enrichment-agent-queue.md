# Enrichment Queue on the Shared Core Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The enrichment queue hands out rows through the shared claim code instead of its own copy, and nobody using it can tell.

**Architecture:** `Services::EnrichmentQueue::Claim` keeps its name and its `call(kind:, user:, limit:)` and becomes a `Services::WorkQueue::Definition` handed to `Services::WorkQueue::Claim`. The shared code gains one optional definition field, `claim_columns`, because an enrichment row also changes status when it is claimed. Submit, Skip, Apply, Requeue and the paid worker keep their own rules.

**Tech Stack:** Rails 8.1, Minitest 6 + fixtures + Mocha, PostgreSQL.

**Spec:** `docs/superpowers/specs/2026-12-16-agent-queues-shared-core-design.md`, "3. Enrichment" and "Constraints". Book submissions are the next PR.

## Global Constraints

- Rails commands run from `web-app/`, prefixed with `mise exec --`. Lint: `bundle exec standardrb`. Never run brakeman. Never commit to `main`; do not push or open a PR without Shane's word.
- No migration, no change to `config/api/v1/admin_openapi.yaml`, to the enrichment prompts, or to the admin page.
- Unchanged for callers: `limit` 1 to 25, default 10; a 30 minute lease (`EnrichmentRequest::LEASE`); given up on after 3 claims (`EnrichmentRequest::MAX_ATTEMPTS`), counted in `attempts`; lowest `priority` first, then lowest id.
- The existing enrichment tests are the proof that nothing changed. The only existing assertion that may change is the SQL text in "the claim query locks with FOR UPDATE SKIP LOCKED".
- The dev database is shared and not disposable: read only, if at all.
- Root-anchor models inside `Services::`. Minitest 6: `assert_nil`. A clean run prints no new warnings.

## Review Focus

1. **An error shown as a Ruby hash.** The shared code returns errors as `{code:, detail:}`; today's callers print strings. The claim endpoint and the paid worker must still answer with the plain sentence. Task 1.
2. **The paid worker claims one row at a time.** When that one row has been abandoned three times, the claim must close it and hand out the next one, not answer "nothing to do". Task 1.
3. **`attempts` in the item an agent receives** counts the claim that just happened, so it must be read after the row is marked. Task 1.
4. **The four queues already on the shared code** go through the rewritten marking step. Their suites must pass untouched. Task 1.

---

### Task 1: The enrichment claim runs on the shared code

**Files:**
- Modify: `web-app/app/lib/services/work_queue/definition.rb`, `web-app/app/lib/services/work_queue/claim.rb`
- Modify: `web-app/app/lib/services/enrichment_queue/claim.rb` (its picking, marking and topping-up code goes), `web-app/app/lib/services/enrichment_queue/research.rb`
- Modify: `web-app/app/controllers/api/v1/admin/books/enrichment_queues_controller.rb`
- Test: `web-app/test/lib/services/work_queue/claim_test.rb`, `web-app/test/lib/services/enrichment_queue/claim_test.rb`, `web-app/test/lib/services/enrichment_queue/research_test.rb`, `web-app/test/controllers/api/v1/admin/books/enrichment_queues_controller_test.rb`

**Interfaces:**
- `WorkQueue::Definition` gains `claim_columns`: an optional Hash of extra columns written with the lease on every row a claim hands out, default `{}`. Values are cast like any `update_all` hash, so an enum takes its symbol.
- `EnrichmentQueue::Claim.call(kind:, user:, limit: WorkQueue::Claim::DEFAULT_LIMIT) -> WorkQueue::Lease::Result`. `user:` stays required and may be nil. `data` keeps its four keys (`items`, `lease_token`, `lease_expires_at`, `remaining`). An unknown kind is `Lease.failure(:invalid, <the UnknownKind message>)`, not a raise.
- `EnrichmentQueue::Claim` no longer defines `Result`, `MAX_LIMIT`, `DEFAULT_LIMIT` or `MAX_PASSES`. The controller reads the limits from `::Services::WorkQueue::Claim`.

- [ ] **Step 1: Pin today's behaviour before touching it**

Add to `enrichment_queue/claim_test.rb`:

```ruby
test "a row handed out already shows this claim" do
  data = claim(limit: 1).data
  item = data[:items].sole
  assert_equal ["claimed", data[:lease_token], 1], [item.status, item.lease_token, item.attempts]
end

test "a one-row claim whose row was abandoned hands out the next one" do
  @rows.first.update!(status: :claimed, attempts: 3, lease_expires_at: 1.minute.ago, claimed_by: @user)
  assert_equal [@rows.second.id], claim(limit: 1).data[:items].map(&:id)
  assert_equal ["abandoned", 3, @user.id], [@rows.first.reload.outcome, @rows.first.attempts, @rows.first.claimed_by_id]
end

test "a row closed because its gap was filled keeps the claim that found out" do
  EnrichmentQueueTestType.needed = false
  claim(limit: 1)
  assert_equal ["no_longer_needed", 1, @user.id], [@rows.first.reload.outcome, @rows.first.attempts, @rows.first.claimed_by_id]
end
```

Run: `mise exec -- bin/rails test test/lib/services/enrichment_queue`. Expected: PASS, all of it, on the old code. If one of the three fails, the test is wrong about today's behaviour: fix the test, not the code.

- [ ] **Step 2: Commit the pins**

`git commit -m "Enrichment queue: pin how a claim marks and closes rows"`

- [ ] **Step 3: Write the failing tests**

In `work_queue/claim_test.rb`:

```ruby
test "claim_columns are written on the rows handed out, before keep is asked" do
  exhausted = reviewable_submission(created_at: 2.days.ago)
  exhausted.update_columns(claims: 3)
  row = reviewable_submission(created_at: 1.day.ago)
  seen = []
  definition = queue
  definition.claim_columns = {review_status: :approved}
  definition.keep = ->(claimed) { seen << claimed.review_status }

  result = Claim.call(queue: definition, user: @admin)

  assert_equal ["approved"], seen
  assert_equal [[row.id, "approved", 1]], result.data[:items].map { |item| [item.id, item.review_status, item.claims] }
  assert_equal "needs_human", exhausted.reload.review_status
end
```

Also there: "the pick locks only its own table and skips locked rows" (one query contains `FOR UPDATE OF "books_book_submissions" SKIP LOCKED`, captured the way the enrichment test captures it), and `claim_columns` is `{}` in "the definition defaults".

In `research_test.rb`: with `Claim.call` stubbed to return `WorkQueue::Lease.failure(:invalid, "no claim today")`, `Research.call(kind: "books.test_type").errors` is `["no claim today"]`.

In `enrichment_queues_controller_test.rb`: with the same stub, claiming answers 422 and `json["detail"]` is `"no claim today"`. Use `assert_response`: the contract documents no 422 here, because the controller checks the type and the limit first.

In `enrichment_queue/claim_test.rb`: the lock test's fragment becomes `FOR UPDATE OF "enrichment_requests" SKIP LOCKED`, and the unknown kind test also asserts `result.errors.first[:code]` is `:invalid`.

Run: `mise exec -- bin/rails test test/lib/services/work_queue test/lib/services/enrichment_queue test/controllers/api/v1/admin/books/enrichment_queues_controller_test.rb`. Expected: the new and changed ones FAIL, except the core's lock test, which passes already (nothing covered it before).

- [ ] **Step 4: Add `claim_columns` to the shared claim**

`Definition` gets the field, its default and its comment. `Claim#mark_claimed` becomes one `update_all` with a Hash, so the extra columns are cast: the lease columns, the counter as `Arel.sql("<quoted counter> + 1")`, `updated_at`, then `claim_columns` merged in.

- [ ] **Step 5: Turn the enrichment claim into a definition**

The definition, in `EnrichmentQueue::Claim`:

| Field | Value |
|---|---|
| `model` | `::EnrichmentRequest` |
| `claimable` | the kind's rows through the existing `for_kind` and `claimable` scopes |
| `order` | `[:priority, :id]` |
| `counter`, `max_claims`, `lease_duration` | `:attempts`, `MAX_ATTEMPTS`, `LEASE` |
| `claim_columns` | `{status: :claimed}` |
| `give_up` | one update: `skipped`, outcome `abandoned` |
| `keep` | record gone: delete the row, false. `type.still_needed?(record)`: true. Otherwise close it as `done`, outcome `no_longer_needed`, false |

Both closings set `resolved_via: :system`, `resolved_at`, `updated_at` and clear the lease, from one shared Hash. Neither touches `attempts` or `claimed_by_id`. The class comment keeps why `user` is required but may be nil, and points at `WorkQueue::Claim` for the rest.

The controller's 422 and `Research`'s failure use the errors' `detail`.

- [ ] **Step 6: Run the tests**

Run the Step 3 command plus `test/lib/services/books/queue_types test/lib/services/corrections test/lib/services/lists test/lib/services/match_decisions test/lib/services/duplicate_candidates test/sidekiq/enrichment_queue test/integration/api/v1/admin_contract_coverage_test.rb`, then `bundle exec standardrb`. Expected: PASS, no offenses. `git diff` on existing tests shows only the lock assertion and the added `:invalid` assertion.

- [ ] **Step 7: Commit**

`git commit -m "Enrichment queue: claim through the shared work queue"`

---

### Task 2: Docs, and the wording left over from the duplicates PR

**Files:**
- Modify: `docs/features/work-queue.md`, `docs/features/enrichment-queue.md`, `docs/features/mcp-server.md`, `docs/manifest.yml`
- Modify: `web-app/app/lib/services/books/book_submissions/claim.rb` (one comment)
- Modify: `web-app/config/mcp/books/prompts/duplicates.md.erb`, `web-app/app/controllers/api/v1/admin/books/duplicate_candidates_controller.rb`
- Test: `web-app/test/lib/services/agent_prompts_test.rb`, `web-app/test/controllers/api/v1/admin/books/duplicate_candidates_controller_test.rb`

- [ ] **Step 1: Change the two duplicates tests first**

- Prompt test: the sentence about a pair showing `being_rebuilt` ends "leave it alone: a re-import is emptying one of its books. The pair closes if that book is deleted, and comes back to the queue if the book stays." (Today it says the pair always closes, which is wrong when the re-import keeps the book: see `DuplicateCandidates::BeingRebuilt`.)
- The controller test for a merge where one record is gone: 422, and the detail does not match `/list the queue/`. Add one if no test covers that case.

Run both files. Expected: FAIL.

- [ ] **Step 2: Change the wording**

The prompt sentence as above. The 422 reads "One record of this pair no longer exists, so there is nothing to merge. Dismiss the pair." Rename the two tests called "... is a 404 that says to list again" to "... is a 404 that says to move on", which is what they assert.

Run both files. Expected: PASS.

- [ ] **Step 3: Update the docs**

- `work-queue.md`: a `claim_columns` row in the definition table. A section "Enrichment: the fifth queue" after the duplicates one: what its definition says; that giving up and a filled gap close the row, so it has no "needs a person"; that Submit and Skip use neither token rule but their own (status and token, a late answer still counts), and why. The `Handover` bullet also names book submissions among the queues that keep their own. "Later moves" names only book submissions.
- `enrichment-queue.md`, the **Claim** paragraph: the same facts, now as a definition on the shared core, with a link to `work-queue.md`.
- `mcp-server.md`: "The enrichment queues" says the claim runs on the shared core. The duplicates prompt summary adds the `being_rebuilt` exception to "decide every pair".
- `manifest.yml`: the work queue summary names enrichment as the fifth queue.
- The comment in `book_submissions/claim.rb` says it is modelled on `Services::WorkQueue::Claim`, not on the enrichment claim.

Run: `mise exec -- bin/rails test test/lint/docs_manifest_test.rb`. Expected: PASS.

- [ ] **Step 4: Commit**

`git commit -m "Docs: enrichment is the fifth queue on the shared core; fix duplicates wording"`

---

## Before the PR

1. `mise exec -- bin/rails test` and `bundle exec standardrb`: 0 failures, no offenses, no new warnings.
2. `git diff origin/main --stat` touches no migration, no `admin_openapi.yaml`, no enrichment prompt and no view.
3. Playwright, with port 3000 confirmed as this worktree's: `enrichment-queues.spec.ts` and `duplicates-copy-prompt.spec.ts`. No page changes, so no new spec.

## After the deploy

Nothing to run. The next enrichment agent run uses the new code. A read-only check on production that claimed rows carry a lease and `attempts` is enough.
