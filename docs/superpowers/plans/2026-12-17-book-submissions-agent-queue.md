# Book Submissions on the Shared Core Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The book submissions review queue hands out rows and checks leases through the shared work queue code instead of its own copies, and nobody using it can tell.

**Architecture:** `Services::Books::BookSubmissions::Claim` keeps its name and its `call(user:, limit:)` and becomes a `Services::WorkQueue::Definition` handed to `Services::WorkQueue::Claim`. `BookSubmissions::Lease` keeps its name, so the review services do not change, but the rules it copied now come from `Services::WorkQueue::Lease`; it keeps only what is its own. This is the last of the four queues in the spec.

**Tech Stack:** Rails 8.1, Minitest 6 + fixtures + Mocha, PostgreSQL.

**Spec:** `docs/superpowers/specs/2026-12-16-agent-queues-shared-core-design.md`, "4. Book submissions" and "Constraints". The pattern is PR #641 (enrichment): `web-app/app/lib/services/enrichment_queue/claim.rb`.

## Global Constraints

- Rails commands run from `web-app/`, prefixed with `mise exec --`. Lint: `bundle exec standardrb`. Never run brakeman. Never commit to `main`; do not push or open a PR without Shane's word.
- No migration, no change to `config/api/v1/admin_openapi.yaml`, to any prompt, or to any view.
- Unchanged for callers: `limit` 1 to 25, default 10; a 30 minute lease; a row handed out 3 times without an answer becomes `needs_human` with the note `abandoned by agents`, verbatim; oldest first, then lowest id; only readers' rows are handed out.
- The strict token rule stays: through the API every write needs the live matching token; the admin page needs none.
- One message changes, and only this one: a wrong or missing token answers "the lease token does not match this item" where it said "this submission".
- The existing book submissions tests are the proof that nothing else changed. No existing assertion may be weakened or replaced.
- The dev database is shared and not disposable: read only, if at all.
- Root-anchor models inside `Services::`. Minitest 6: `assert_nil`. A clean run prints no new warnings.

## Review Focus

1. **A stale token.** An agent whose lease another agent has since taken calls approve, merge, reject, skip or details: 409, and nothing is written. The existing service tests cover each; they must pass untouched.
2. **A bad note on a merge.** Text with a NUL or invalid UTF-8 is refused before the merge runs, not after. Existing tests in `merge_test.rb`; untouched.
3. **A row the agents gave up on** is stamped as closed by the system, with no reviewer, and keeps how often it was claimed and by whom. Pinned in Task 1.
4. **The admin page on a held row** still needs no token, and still approves a row flagged `needs_human`. Existing tests; untouched.
5. **Everything that builds a `BookSubmissions::Lease::Result` by hand** (two other services and four test files) still works, because the name stays.

---

### Task 1: The claim and the lease rules come from the shared code

**Files:**
- Modify: `web-app/app/lib/services/books/book_submissions/claim.rb` (its picking, marking and topping-up code goes)
- Modify: `web-app/app/lib/services/books/book_submissions/lease.rb`
- Modify: `web-app/app/controllers/api/v1/admin/books/book_submissions_controller.rb` (`claim_limit` only)
- Test: `web-app/test/lib/services/books/book_submissions/claim_test.rb`, `web-app/test/lib/services/books/book_submissions/approve_test.rb`

**Interfaces:**
- `BookSubmissions::Claim.call(user:, limit: WorkQueue::Claim::DEFAULT_LIMIT) -> WorkQueue::Lease::Result`, `data` with the same four keys (`items`, `lease_token`, `lease_expires_at`, `remaining`). It keeps `ABANDONED`. It no longer defines `Result`, `MAX_LIMIT`, `DEFAULT_LIMIT`, `MAX_CLAIMS` or `MAX_PASSES`; the controller reads the limits from `::Services::WorkQueue::Claim`.
- `BookSubmissions::Lease` after the change:
  - `Result` is `::Services::WorkQueue::Lease::Result` (same name, same shape).
  - `success`, `failure`, `via!`, `lease_failure` and `guard` forward to `::Services::WorkQueue::Lease` with the same arguments. They hold no rule of their own.
  - Its own, unchanged: `acting`, `closing`, `input_failure`, `url?`, and the constants `DURATION`, `ADMIN_ROW_REFUSAL`, `MAX_SOURCES`, `MAX_URL`, `OPEN_REVIEWS`.
  - Gone: `token_matches?`, `clean?`, `VIAS`, `MAX_NOTE`.

- [ ] **Step 1: Pin today's behaviour before touching it**

Add to `claim_test.rb`:

```ruby
test "a row handed out already shows this claim" do
  row = reviewable_submission

  result = Claim.call(user: @admin, limit: 1)

  item = result.data[:items].sole
  assert_equal [row.id, result.data[:lease_token], 1, @admin.id], [item.id, item.lease_token, item.claims, item.claimed_by_id]
end

test "a row the agents gave up on is closed by the system and keeps its claim history" do
  row = reviewable_submission
  row.update_columns(claims: 3, lease_token: "gone", lease_expires_at: 1.hour.ago, claimed_by_id: @admin.id)

  Claim.call(user: @admin)

  row.reload
  assert_equal [3, @admin.id], [row.claims, row.claimed_by_id]
  assert_nil row.reviewed_by_id
  assert_nil row.lease_expires_at
  assert_not_nil row.reviewed_at
end
```

Run: `mise exec -- bin/rails test test/lib/services/books/book_submissions`. Expected: PASS, all of it, on the old code. If a pin fails, the pin is wrong about today's behaviour: fix the pin, not the code.

- [ ] **Step 2: Commit the pins**

`git commit -m "Book submissions: pin how a claim marks rows and gives up"`

- [ ] **Step 3: Write the failing test**

In `approve_test.rb`, in "the API needs a live matching lease", the two token lines gain the new message:

```ruby
assert_failure approve(lease_token: nil), :conflict, "does not match this item"
assert_failure approve(lease_token: "other"), :conflict, "does not match this item"
```

Run that file. Expected: FAIL, the detail says "this submission".

- [ ] **Step 4: Move the lease rules**

Rewrite `lease.rb` to the interface above. `input_failure` keeps its signature, its order (note, then sources) and its messages; its note check becomes `::Services::WorkQueue::Lease.note_failure(note, required: true)`, and `url?` uses the shared `clean?`. The module comment says which rules are shared and which are this queue's own, and why the name stays (the review services, `PromoteProvisionalBook` and several tests use it).

Run: `mise exec -- bin/rails test test/lib/services/books/book_submissions test/lib/services/books/promote_provisional_book_test.rb`. Expected: PASS, including Step 3's test.

- [ ] **Step 5: Turn the claim into a definition**

| Field | Value |
|---|---|
| `model` | `::Books::BookSubmission` |
| `claimable` | the `reviewable` scope (the core adds "no live lease") |
| `order` | `[:created_at, :id]` |
| `lease_duration` | `Lease::DURATION` |
| `give_up` | one update: `review_status: :needs_human`, `review_note: ABANDONED`, `reviewed_via: :system`, `reviewed_by_id: nil`, `reviewed_at` and `updated_at` now, the lease cleared |

`counter` and `max_claims` are the definition's defaults (`claims`, 3). No `keep`, no `claim_columns`. The class comment keeps why `claims` is its own column and not `attempts`, and points at `WorkQueue::Claim` for the rest.

In the controller's `claim_limit`, name `::Services::WorkQueue::Claim::DEFAULT_LIMIT` and `::Services::WorkQueue::Claim::MAX_LIMIT` directly.

- [ ] **Step 6: Run the tests**

Run: `mise exec -- bin/rails test test/lib/services/books/book_submissions test/lib/services/books/promote_provisional_book_test.rb test/lib/services/work_queue test/lib/services/lists test/controllers/api/v1/admin/books/book_submissions_controller_test.rb test/controllers/api/v1/admin/books/list_items_controller_test.rb test/controllers/admin/books/book_submissions_controller_test.rb test/integration/api/v1/admin_contract_coverage_test.rb`, then `mise exec -- bundle exec standardrb` on the changed files. Expected: PASS, no offenses. `git diff` on existing tests shows only Step 3's two fragments.

- [ ] **Step 7: Commit**

`git commit -m "Book submissions: claim and lease rules from the shared work queue"`

---

### Task 2: Docs

**Files:**
- Modify: `docs/features/work-queue.md`, `docs/features/user-added-books.md`, `docs/features/mcp-server.md`, `docs/manifest.yml`

- [ ] **Step 1: Update the docs to match the code as it now is**

- `work-queue.md`:
  - The strict rule's row in the token table no longer says book submissions use their own copy.
  - A section "Book submissions: the sixth queue" after the enrichment one: what its definition says; that giving up moves a row to `needs_human` with the note, stamped as the system's; and that `BookSubmissions::Lease` keeps the acting reviewer, the closing columns, the source-URL rules and the refusal of admin-requested rows, and forwards the rest.
  - The "Later moves" section goes: nothing is left to move.
  - Check the opening lines and "The pieces" for anything this makes false.
- `user-added-books.md`, the **Leases** paragraph: the claim is a definition on the shared core, with a link to `work-queue.md`. The facts in it do not change.
- `mcp-server.md`, "Book submission tools": one clause saying the claim and lease rules are the shared core's.
- `manifest.yml`: the work queue summary names book submissions (30 minutes) as the sixth queue, wrapped to its neighbours' width.

Run: `mise exec -- bin/rails test test/lint/docs_manifest_test.rb`. Expected: PASS.

- [ ] **Step 2: Commit**

`git commit -m "Docs: book submissions are the sixth queue on the shared core"`

---

## Before the PR

1. `mise exec -- bin/rails test` and `bundle exec standardrb`: 0 failures, no offenses, no new warnings.
2. `git diff origin/main --stat` touches no migration, no `admin_openapi.yaml`, no prompt and no view.
3. Playwright, with port 3000 confirmed as this worktree's: the book submissions admin spec(s) under `e2e/tests/books/admin/`. No page changes, so no new spec.

## After the deploy

Nothing to run. With this merged, every queue the spec names is on the shared core.
