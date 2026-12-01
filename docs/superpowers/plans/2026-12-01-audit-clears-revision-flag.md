# Audit clears items_need_revision Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `finish_list_audit` accepts `rows_match_source: true`, which clears the list's `items_need_revision` flag as part of a verified audit with nothing pending.

**Architecture:** The finish service gains one keyword. Inside its existing lock, it validates the keyword and clears the flag before it takes the `after` snapshot, so the existing diff records the change. The API controller passes the key through. OpenAPI (which also generates the MCP tool), the audit prompt and the docs describe it.

**Tech Stack:** Rails 8, Minitest, committee OpenAPI conformance (`assert_api_response_conform`).

**Spec:** `docs/superpowers/specs/2026-12-01-audit-clears-revision-flag-design.md`

## Global Constraints

- Run Rails commands from `web-app/`. Lint with `bundle exec standardrb`. No brakeman.
- `update_admin_list` keeps refusing `items_need_revision: false`. Only its message changes.
- `rows_match_source` is a JSON boolean. Any other type, `null` included, is 400. Omitted or `false` keeps today's behaviour exactly.
- Refusal messages, verbatim:
  - `rows_match_source needs a verified verdict`
  - `rows_match_source cannot be used while book requests for this list are pending: #{ids.join(", ")}`

## Review Focus

- The agent flags a list mid-audit, fixes the rows, then finishes with `rows_match_source: true`. The flag ends false, and the audit's `changes` show no flag change, because it was false at the start too. That's acceptable; the test pins it.
- `rows_match_source: true` on a list that was never flagged succeeds and changes nothing.
- A refused finish leaves the flag true and the audit `in_progress`.
- A `needs_details` admin request is not pending, matching `pending_submissions`, so it does not block the clear.
- `rows_match_source: false` on a flagged list leaves the flag set. It is not an error.

---

### Task 1: Finish service clears the flag

**Files:**
- Modify: `web-app/app/lib/services/lists/audits/finish.rb`
- Modify: `web-app/app/lib/services/lists/admin_update.rb:20` (`CLEAR_REFUSAL` text only)
- Test: `web-app/test/lib/services/lists/audits/finish_test.rb`, `web-app/test/lib/services/lists/admin_update_test.rb` (only if it asserts the old message text)

**Interfaces:**
- Produces: `Finish.call(audit:, user:, verdict:, note:, sources:, rows_match_source: false)`. Same `Result`, and the same `failure` shape (not a conflict) for the two new refusals.

- [ ] **Step 1: Write the failing tests** in `finish_test.rb`. Extend the `finish` helper with `rows_match_source: false` and pass it through. Tests:
  - `"rows_match_source clears the flag and the audit records it"`: `@list.update!(items_need_revision: true)` *before* `Start` (re-start in the test so `before` holds true). Then `finish(rows_match_source: true)` → success. `@list.reload.items_need_revision` is false, and `audit.field_changes["fields"]["items_need_revision"] == {"from" => true, "to" => false}`.
  - `"rows_match_source with an unverifiable verdict is refused and changes nothing"`: flagged list, `verdict: "unverifiable", sources: []` → not success, errors `== ["rows_match_source needs a verified verdict"]`, flag still true, `@audit.reload.in_progress?`.
  - `"rows_match_source is refused while a book request for the list is pending"`: create a `:looking_up` admin submission on `@list` (as the existing pending test does) → errors `== ["rows_match_source cannot be used while book requests for this list are pending: #{sub.id}"]`, flag still true, audit in progress.
  - `"a needs_details request does not block rows_match_source"`: an admin submission on `@list` with status `needs_details` → success, flag false.
  - `"rows_match_source on an unflagged list is a no-op"`: success, flag false, `field_changes["fields"]` has no `items_need_revision` key.
  - `"without rows_match_source a flagged list stays flagged"`: flagged, `finish` → success, flag still true.
  - `"a flag set during the audit can be cleared at finish"`: start unflagged, `@list.update!(items_need_revision: true)`, `finish(rows_match_source: true)` → flag false.

- [ ] **Step 2: Run them to make sure they fail**

Run: `bin/rails test test/lib/services/lists/audits/finish_test.rb`
Expected: FAIL / ArgumentError (unknown keyword `rows_match_source`).

- [ ] **Step 3: Implement.** In `Finish`: add the keyword to `self.call` and `initialize` (`@rows_match_source = rows_match_source == true`). After `validation_errors`, still inside the lock, add the two refusals (verdict first, then pending, using the existing `pending_submissions`). When it passes and `@rows_match_source`, `@audit.list.update!(items_need_revision: false)` if the list is flagged. Do this before `Snapshot.call`. Reuse the existing `pending_submissions` result for `field_changes`, rather than querying twice. Change `AdminUpdate::CLEAR_REFUSAL` to `"items_need_revision cannot be set back to false here: finish the audit with rows_match_source: true once every row matches the source, or an admin clears it in the admin UI."`

- [ ] **Step 4: Run the tests**

Run: `bin/rails test test/lib/services/lists/audits/finish_test.rb test/lib/services/lists/admin_update_test.rb test/controllers/api/v1/admin/books/list_writes_controller_test.rb`
Expected: PASS. If a test asserts the old `CLEAR_REFUSAL` text, update it to the constant.

- [ ] **Step 5: Commit**

```bash
git add web-app/app/lib/services/lists web-app/test/lib/services/lists
git commit -m "List audits: finishing with rows_match_source clears items_need_revision"
```

### Task 2: API, OpenAPI and MCP tool

**Files:**
- Modify: `web-app/app/controllers/api/v1/admin/books/list_audits_controller.rb` (`finish`)
- Modify: `web-app/config/api/v1/admin_openapi.yaml` (`AdminListAuditFinishRequest` at ~6262; the finish operation's `description` and `x-mcp.description` at ~4615)
- Test: `web-app/test/controllers/api/v1/admin/books/list_audits_controller_test.rb`

**Interfaces:**
- Consumes: `Finish.call(..., rows_match_source:)` from Task 1.

- [ ] **Step 1: Write the failing tests** in the controller test:
  - `"finish with rows_match_source clears the flag and conforms"`: flag `@first` true, start, `finish(audit_id, {verdict: "verified", note: "Rows match.", sources: ["https://example.com/list"], rows_match_source: true})` → `assert_api_response_conform(status: 200, api: :admin)`, `@first.reload.items_need_revision` false, and `json[:data][:changes][:fields][:items_need_revision] == {from: true, to: false}`.
  - `"finish with rows_match_source and an unverifiable verdict is 422"`: conform at 422, flag still true.
  - Extend `"finish with a missing or wrongly typed field is 400..."`: `rows_match_source: "yes"` and `rows_match_source: nil` are each 400.

- [ ] **Step 2: Run them to make sure they fail**

Run: `bin/rails test test/controllers/api/v1/admin/books/list_audits_controller_test.rb`
Expected: FAIL (unknown key → 422).

- [ ] **Step 3: Implement.** In `finish`, add `rows_match_source` to `body_for`'s allowed keys. When the key is present and the value is not `true`/`false`, return `bad_body("rows_match_source must be true or false")`. Pass `rows_match_source: body["rows_match_source"] == true`. In OpenAPI, add `rows_match_source: {type: boolean, description: ...}` to `AdminListAuditFinishRequest`. Add one sentence to both the operation `description` and `x-mcp.description`: "`rows_match_source: true` clears the list's `items_need_revision` flag when every row now matches the source; it needs a `verified` verdict and no pending book requests for the list (422 otherwise), and it is the only way an agent clears the flag."

- [ ] **Step 4: Run the tests**

Run: `bin/rails test test/controllers/api/v1/admin/books/list_audits_controller_test.rb test/integration/api/v1/admin_contract_coverage_test.rb test/lib/mcp/sites/books_test.rb`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add web-app/app/controllers/api/v1/admin/books/list_audits_controller.rb web-app/config/api/v1/admin_openapi.yaml web-app/test/controllers/api/v1/admin/books/list_audits_controller_test.rb
git commit -m "Admin API: finish_list_audit takes rows_match_source"
```

### Task 3: Prompt, docs, full verification

**Files:**
- Modify: `web-app/config/mcp/books/prompts/list_audit.md.erb`: line 22 ("never set `items_need_revision` back to false"), line 64 ("It is never set back to false"), line 75 (the `verdict` bullet)
- Modify: `web-app/test/lib/services/agent_prompts_test.rb` (expected phrases)
- Modify: `docs/features/list-audits.md` ("Who clears it")

- [ ] **Step 1: Write the failing test.** In the expected-phrases array, replace `"never set \`items_need_revision\` back to false"` with `"finish with \`rows_match_source: true\`"` and `"Never pass \`rows_match_source\` while anything is left unfixed"`. Add a refute (or a test) that the prompt no longer contains `"It is never set back to false"`.

- [ ] **Step 2: Run it to make sure it fails**

Run: `bin/rails test test/lib/services/agent_prompts_test.rb`
Expected: FAIL.

- [ ] **Step 3: Edit the prompt.** Line 22: replace "but never set `items_need_revision` back to false" with "and when every row matches the source by the end, finish with `rows_match_source: true`". Line 64 becomes: "Keep `items_need_revision` true while anything is left unfixed, and say what in the note. When every row now matches the source (you fixed them all, or an earlier flag no longer applies), finish with `rows_match_source: true` and say in the note that the rows match. Never pass `rows_match_source` while anything is left unfixed or a book request is still pending." Line 75: add "pass `rows_match_source: true` when every row now matches the source" to the `finish_list_audit` bullet list.

- [ ] **Step 4: `list-audits.md`.** Under `items_need_revision`, "Who clears it": add the audit path, its two refusals, that the clear shows in the audit's `changes`, and that `update_admin_list` still refuses `false`. Date it 2026-12-01.

- [ ] **Step 5: Full suite and lint**

Run: `bin/rails test` and `bundle exec standardrb`
Expected: 0 failures, 0 errors, no new warnings. standardrb clean.

- [ ] **Step 6: Commit**

```bash
git add web-app/config/mcp/books/prompts/list_audit.md.erb web-app/test/lib/services/agent_prompts_test.rb docs/features/list-audits.md
git commit -m "List audit prompt and docs: rows_match_source clears the revision flag"
```
