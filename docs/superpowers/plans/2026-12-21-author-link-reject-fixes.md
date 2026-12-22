# Author link reject fixes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Rejecting a Wikidata link stops sweeping away the author's VIAF link; an author link reject can be undone (service, API, MCP tool, admin button); the match-decisions Copy prompt stops parking decisions for a person.

**Architecture:** One line removed from `RejectExternalLink#targets`. A new `RestoreExternalLink` service beside it (Result pattern), reached from a new API action `restore_link` (which becomes the MCP tool `restore_match_decision_link` through the OpenAPI document) and a new admin `restore` action with a "Restore link" button. Prompt text edits in `config/mcp/books/`.

**Tech Stack:** Rails 8, Minitest + Mocha + fixtures, OpenAPI-generated MCP tools, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-21-author-link-reject-fixes-design.md`

All paths below are relative to `web-app/` unless they start with `docs/`. Run every command from `web-app/`.

## Global Constraints

- Services live in `app/lib/services/books/authors/`, Result = `Struct.new(:success?, :data, :errors, keyword_init: true)`.
- Restore authorization = reject authorization: API scope `books:admin:merge` plus `::Books::AuthorPolicy#destroy?`; admin `require_domain_delete!`.
- Restore takes no `lease_token` (a rejected decision is reviewed and out of the queue).
- One Wikidata id and one VIAF id per author: restore refuses, changing nothing, when the author already holds one of that type.
- The restored identifier has `source: :admin`.
- The VIAF-to-Wikidata sweep (`stamped_qids`) is unchanged. Only Wikidata-to-VIAF goes.
- Re-run on restore: `::Workflows::Books::AuthorEnrichment.start(author, initiated_by: "restore_external_link", options: {refresh: true}, start_after: RejectExternalLink::RERUN_DELAY.seconds.from_now, supersede: true)`, planned inside the transaction.
- Lint with `bundle exec standardrb`; never `bin/rubocop`, never brakeman. A clean `bin/rails test` emits no new warnings.
- No migration, so no annotation change expected.
- Copy for the notice: "Link restored." Review-note shape: `"Link restored."` plus `" Earlier note: #{old}"` when one exists (mirrors `RejectExternalLink#mark_rejected`).

## Review Focus

1. Restoring a Wikidata decision whose rejected siblings include one reached through a `redirected_from` id: every one flips, and `RejectedRecords` bans none of the item's ids afterwards (Task 2 test "lifts the ban on every id of the item").
2. Restoring a VIAF decision whose reject swept a Wikidata decision: the Wikidata decision stays rejected and its QID stays banned (Task 2 test "leaves the other finder's decisions rejected").
3. Restoring while the author holds a different id of the same type: refused, no verdict, identifier or run changes (Task 2 test "refuses when the author holds another id of that type").
4. Restoring the same decision twice: the second call is a refusal with code `:conflict`, and a 409 through the API (Tasks 2 and 3).
5. A Wikidata reject with a VIAF decision whose evidence names the same QID: the VIAF decision, its identifier and its facts stay (Task 1, the rewritten sweep test).

---

### Task 1: Stop the Wikidata-to-VIAF sweep

**Files:**
- Modify: `app/lib/services/books/authors/reject_external_link.rb` (class comment; `targets`; delete `viaf_decisions_linked_to`; `wikidata_decisions_for` can return just the decisions if `final_ids` loses its only caller, so simplify it and its comment)
- Modify: `app/views/admin/match_decisions_base/_actions.html.erb:22` (confirm text)
- Modify: `config/api/v1/admin_openapi.yaml` (`rejectMatchDecisionLink` description and `x-mcp.description`)
- Modify: `docs/features/books-author-enrichment.md` § "Rejecting a link" (~lines 538-549)
- Modify: `docs/superpowers/specs/2026-09-27-books-author-importer-design.md` (add a dated amendment line after the increment 5 amendment, ~line 582)
- Test: `test/lib/services/books/authors/reject_external_link_test.rb` (the tests at ~147 and ~244)

**Interfaces:**
- Produces: `RejectExternalLink#targets` returns, for a Wikidata decision, only Wikidata `[decision, "wikidata", key]` triples.

- [ ] **Step 1: Rewrite the two sweep tests**

Rename the ~147 test to `"rejecting a Wikidata decision leaves a VIAF decision whose cluster names the same Wikidata item"`. Same setup. Assert:
```ruby
assert_equal [wikidata], result.data[:decisions]
assert_nil viaf.reload.verdict
assert @author.reload.identifiers.exists?(identifier_type: "books_author_viaf", value: "5391")
assert_equal "female", @author.gender
```
Rewrite the ~244 test ("…VIAF decision linked to a sibling the sweep reached") the same way: the Wikidata siblings it reaches are still all rejected, and the VIAF decision is untouched (`assert_nil viaf.reload.verdict`). Keep every VIAF-to-Wikidata test as it is.

- [ ] **Step 2: Run to see them fail**

Run: `bin/rails test test/lib/services/books/authors/reject_external_link_test.rb`
Expected: the two rewritten tests FAIL (the VIAF decision comes back rejected). Everything else passes.

- [ ] **Step 3: Remove the sweep**

In `targets`, the Wikidata branch returns only `wikidata_targets`. Delete `viaf_decisions_linked_to`. In the class comment, replace "The other way: rejecting a Wikidata decision also rejects every VIAF decision whose cluster names that Wikidata id as its own link, one hop, never chased further." with a sentence saying a Wikidata reject leaves VIAF decisions alone: a Wikidata link reached through the VIAF record that turns out wrong says the Wikidata item is wrong, not the VIAF record (spec 2026-12-21).

- [ ] **Step 4: Run the file**

Run: `bin/rails test test/lib/services/books/authors/reject_external_link_test.rb`
Expected: PASS.

- [ ] **Step 5: Update the copy and docs**

- Confirm text: drop "any linked Wikidata or VIAF decision for the same person is rejected with it". Say instead that a rejected VIAF link also rejects the Wikidata link it brought in, and a rejected Wikidata link leaves the VIAF link alone.
- OpenAPI `rejectMatchDecisionLink`: summary becomes "Reject a Wikidata or VIAF link". In both descriptions replace "PERMANENTLY" / "it cannot be undone" with "undo it with restore_match_decision_link". Say that rejecting a Wikidata link does not touch the author's VIAF link, so check that one separately.
- `books-author-enrichment.md`: rewrite the "It runs the other way too (increment 5)…" sentences to the new behaviour, citing the 2026-12-21 spec.
- Importer design: add *(Amended 2026-12-21: the Wikidata-to-VIAF direction is removed; see 2026-12-21-author-link-reject-fixes-design.md.)*

- [ ] **Step 6: Run related tests and lint**

Run: `bin/rails test test/lib/services/books/authors/ test/controllers/admin/ test/lib/mcp/ && bundle exec standardrb`
Expected: PASS, no offenses. If an MCP description test pins "it cannot be undone", update it to the new wording.

- [ ] **Step 7: Commit**

`git commit -m "Reject link: a Wikidata reject no longer sweeps the VIAF link"`

---

### Task 2: `RestoreExternalLink` service

**Files:**
- Create: `app/lib/services/books/authors/restore_external_link.rb`
- Create: `test/lib/services/books/authors/restore_external_link_test.rb` (copy the helper methods `decision`, `ledger`, `filled`, `hold`, `viaf_decision` from `reject_external_link_test.rb`; set up with `stub_workflow_dispatch` the same way)

**Interfaces:**
- Consumes: `RejectedRecords::FINDERS`, `RejectedRecords#include?(source, key)`, `RejectExternalLink::OWN_IDENTIFIER`, `RejectExternalLink::RERUN_DELAY`.
- Produces: `Services::Books::Authors::RestoreExternalLink.call(decision:, user:) -> Result`
  - success: `data: {decisions: [MatchDecision] (this decision first), identifier: Identifier}`
  - failure: `errors: [String]`, `data: {code: :conflict}` when the decision is not rejected; `data: {code: :invalid}` for every other refusal.

- [ ] **Step 1: Write the failing tests**

Each test rejects first with `RejectExternalLink.call` (stub the planner with `::Workflows::Books::AuthorEnrichment.stubs(:start)` for the reject), then restores. Use `expects(:start).with(@author, initiated_by: "restore_external_link", options: {refresh: true}, start_after: anything, supersede: true)` where a re-run is expected, and `.never` where refused.

- `"restores a rejected VIAF link: confirmed, reviewed, identifier back as admin, re-run planned"`: `assert result.success?`; `assert decision.reload.verdict_confirmed?`; `assert_equal "Link restored. Earlier note: Link rejected.", decision.review_note`; `assert_equal @user, decision.reviewed_by`; the author holds `books_author_viaf` with that value and `source_admin?`; `assert_not RejectedRecords.new(@author.reload).include?(:viaf, key)`.
- `"lifts the ban on every id of the item"`: Wikidata decision "Q2" with a ledger row `"wikidata_qid" => filled("Q2", redirected_from: ["Q1"])`, plus an older sibling decision keyed "Q1". Reject the first (both are rejected). Restore it: both decisions `verdict_confirmed?`; `RejectedRecords.new(@author.reload)` includes neither "Q1" nor "Q2"; the author holds `books_author_wikidata_qid` "Q2" only.
- `"restores same-key VIAF siblings"`: two VIAF decisions with key "5391". Reject one, restore it, and both are confirmed.
- `"leaves the other finder's decisions rejected"`: VIAF decision "5391" whose ledger stamps `"wikidata_qid" => filled("Q9")`, plus a Wikidata decision "Q9". Rejecting the VIAF decision also rejects the Wikidata one. After restoring the VIAF decision, the Wikidata decision is still `verdict_rejected?` and `RejectedRecords#include?(:wikidata, "Q9")` is still true.
- `"refuses a decision that is not rejected"`: `refute result.success?`; `assert_equal :conflict, result.data[:code]`; no identifier created.
- `"refuses when the author holds another id of that type"`: after the reject, `hold(:books_author_viaf, "8888")`. Then `refute result.success?`, `:invalid`, and the error includes "8888". The decision is still rejected and no run is planned.
- `"refuses when another author holds the id"`: another `::Books::Author` holds the same VIAF value. `:invalid`, and the error names that author's id.
- `"refuses an unmatched decision and a decision of another finder"`: `:invalid` for each.
- `"refuses when the subject is no longer an author"`: `decision.update_columns(subject_type: "Books::Book", subject_id: books(...).id)`. Check `test/fixtures/books_books.yml` for a real fixture name. `:invalid`.

- [ ] **Step 2: Run to see them fail**

Run: `bin/rails test test/lib/services/books/authors/restore_external_link_test.rb`
Expected: FAIL with `NameError: uninitialized constant …RestoreExternalLink`.

- [ ] **Step 3: Implement the service**

Class comment: why it exists (the 2026-12-21 spec), what it puts back, and what it leaves (the other finder's decisions, the ledger facts; the re-run re-derives those).

Flow, in one `ActiveRecord::Base.transaction` with `decision.lock!`:
1. Refusals in this order, checked before the transaction except the verdict check, which runs again under the lock: finder not in `RejectedRecords::FINDERS`, not matched, or no key → `:invalid`; not `verdict_rejected?` → `:conflict` ("This link is not rejected."); subject not a `::Books::Author` → `:invalid`; author holds an identifier of `OWN_IDENTIFIER[source]` → `:invalid`, "The author holds #{type} #{value}: remove it first."; another author holds `(type, key)` → `:invalid`, "#{key} belongs to author #{id}.".
2. Restore set = this author's rejected, matched decisions of the same finder whose banned ids intersect this decision's. A decision's banned ids are its key, plus, for Wikidata, the `redirected_from` values on its own ledger rows (read them in one `Enrichment.where(match_decision_id: …)` query, as `RejectedRecords#redirected_from_by_decision` does). This decision goes first.
3. For each: `update!(verdict: :confirmed)`, then `review!(by: user, note: "Link restored." + earlier note)`.
4. `author.identifiers.create!(identifier_type: type, value: key, source: :admin)`.
5. Plan the re-run (Global Constraints).

Return the Result as specified. Keep sibling-finding in this class (the reject's helpers filter rejected decisions out of their pool, so they can't be reused as they stand).

- [ ] **Step 4: Run the tests**

Run: `bin/rails test test/lib/services/books/authors/restore_external_link_test.rb test/lib/services/books/authors/reject_external_link_test.rb`
Expected: PASS.

- [ ] **Step 5: Lint and commit**

`bundle exec standardrb app/lib/services/books/authors/restore_external_link.rb test/lib/services/books/authors/restore_external_link_test.rb`
`git commit -m "Add RestoreExternalLink: undo an author link reject"`

---

### Task 3: API action and MCP tool `restore_match_decision_link`

**Files:**
- Modify: `config/routes.rb:797` (add `post "match_decisions/:id/restore_link", to: "match_decisions#restore_link", constraints: {id: /\d+/}` beside `reject_link`)
- Modify: `app/controllers/api/v1/admin/books/match_decisions_controller.rb` (header comment line, `require_scopes restore_link: "books:admin:merge"`, a `restore_link` action)
- Modify: `config/api/v1/admin_openapi.yaml` (new path `/api/v1/admin/match_decisions/{id}/restore_link`, operationId `restoreMatchDecisionLink`, plus request and response schemas modelled on `MatchDecisionRejectLinkRequest` / `AdminMatchDecisionRejectLink`)
- Test: `test/controllers/api/v1/admin/books/match_decisions_controller_test.rb`, `test/lib/mcp/admin_catalog_test.rb`, plus whichever of `test/lib/mcp/tool_directory_test.rb` / `test/controllers/api/mcp_admin_controller_test.rb` pins the tool list or count

**Interfaces:**
- Consumes: `RestoreExternalLink.call(decision:, user:)` (Task 2).
- Produces: `POST /api/v1/admin/match_decisions/:id/restore_link {note?}` returns 200 `{data: {decision: MatchDecisionResource, restored: [ids], identifier: IdentifierResource}}`. 409 when not rejected; 422 for other refusals, with the detail; 403 without `AuthorPolicy#destroy?`; 404 outside the books queue. MCP tool `restore_match_decision_link`, not destructive.

- [ ] **Step 1: Write the failing controller tests**

Mirror the existing `reject_link` tests' token and user setup:
- `"restore_link restores a rejected link"`: 200, `response.parsed_body.dig("data", "restored")` includes the id, and the identifier is back.
- `"restore_link appends the note"`: the review note ends with `" — <note>"`.
- `"restore_link is 409 for a decision that is not rejected"`.
- `"restore_link is 422 when the author holds another id"`, with the service's detail in the problem.
- `"restore_link is 403 for a user who may not delete authors"`, and 403 for a token without `books:admin:merge`.

In `admin_catalog_test.rb`: the count goes `114` → `115`, and `restore_match_decision_link` joins the expected names. Do not add `restoreMatchDecisionLink` to `DESTRUCTIVE`.

- [ ] **Step 2: Run to see them fail**

Run: `bin/rails test test/controllers/api/v1/admin/books/match_decisions_controller_test.rb test/lib/mcp/`
Expected: FAIL (no route, count 114).

- [ ] **Step 3: Implement**

`restore_link` follows `reject_link`'s shape without the lease. Read `note` with `text_param!(:note, required: false, max_length: NOTE_LIMIT)`, find the decision, run the same AuthorPolicy gate with the message "Your account may not delete authors, so it may not restore their links.", and check `entry&.rejectable?` (422 otherwise). Call the service. Map `data[:code] == :conflict` to `::Api::Problem.new(:conflict, …)` and anything else to `:unprocessable`. Append the note as `reject_link` does, log `event=api_admin_restore_link …`, and render.

OpenAPI `x-mcp.description` (exact meaning, wording free): "Undoes reject_match_decision_link for one decision: marks it and its same-record siblings confirmed, puts the identifier back on the author and starts the author's enrichment again. Use it only for a link you have shown is this author. Refused (422) when the author already holds another id of that type (remove it first) or another author holds this one; a 409 means the decision is not rejected. Takes no lease_token."

- [ ] **Step 4: Run the tests**

Run: `bin/rails test test/controllers/api/ test/lib/mcp/`
Expected: PASS.

- [ ] **Step 5: Lint and commit**

`bundle exec standardrb`
`git commit -m "API + MCP: restore_match_decision_link"`

---

### Task 4: "Restore link" on the admin audit page

**Files:**
- Modify: `config/routes.rb` (~line 1074, the books `resources :match_decisions` member block: `post :restore`)
- Modify: `app/controllers/admin/match_decisions_base_controller.rb` (`:restore` in the `set_decision` and `require_domain_delete!` before_actions, a `restore` action, `restore_decision_path` helper exposed with the other path helpers on line 29)
- Modify: `app/views/admin/match_decisions_base/_actions.html.erb` (button)
- Modify: `lib/tasks/e2e.rake` (nothing new, unless the state task needs a field)
- Modify: `e2e/tests/books/admin/reject-link.spec.ts`
- Test: the admin match decisions controller test for books (find it: `grep -rln "reject_admin_books_match_decision_path" test/controllers`)

**Interfaces:**
- Consumes: `RestoreExternalLink.call(decision:, user:)`.
- Produces: `POST /admin/match_decisions/:id/restore` (books routes only), redirect to the decision with notice "Link restored. The author's enrichment runs again.", or alert with the errors.

- [ ] **Step 1: Write the failing controller tests**

- An admin posting restore on a rejected decision gets a redirect to the decision and the decision is confirmed.
- A user without domain delete gets the same refusal `reject` gives (copy the existing reject permission test).
- Restoring a non-rejected decision redirects with an alert and changes nothing.

- [ ] **Step 2: Run to see them fail**

Run: `bin/rails test <that controller test file>`
Expected: FAIL (no route).

- [ ] **Step 3: Implement the route, the action and the button**

Action: like `reject`, guarded by `entry&.rejectable?`, calling `Services::Books::Authors::RestoreExternalLink` directly. Button: shown when `entry&.rejectable? && current_user_can_delete? && decision.matched? && decision.selected_candidate && decision.verdict_rejected?`. Label "Restore link", `class: "btn btn-sm"`, `form: {data: {testid: "restore-form", turbo_confirm: "Restore this link? The identifier goes back on the author, this decision is marked confirmed, and the author's enrichment runs again."}}`.

- [ ] **Step 4: Extend the E2E**

Add a second serial test after the reject test in `reject-link.spec.ts`: `"restoring the link puts the identifier back and confirms the decision"`. Go to the decision, accept the dialog and click "Restore link". Expect the alert to contain "Link restored.", `decision-verdict` to contain "confirmed", the "Restore link" button count to be 0 and "Reject link" to be visible. Expect `reject_link_state` to equal `{wikidata_qids: ["Q4115189"], birth_year: null, links: []}`. The birth year and link stay gone because the re-run skips the placeholder.

- [ ] **Step 5: Run**

Run: `bin/rails test <controller test file> && bundle exec standardrb`
Expected: PASS.
E2E: `yarn build:all`, start `bin/rails server` (check port 3000 is yours first, per AGENTS.md), then `yarn test:e2e e2e/tests/books/admin/reject-link.spec.ts`
Expected: 2 passed.

- [ ] **Step 6: Commit**

`git commit -m "Admin: Restore link on a rejected Wikidata/VIAF decision"`

---

### Task 5: Prompt and usage text

**Files:**
- Modify: `config/mcp/books/prompts/match_decisions.md.erb`
- Modify: `config/mcp/books/prompts/_split_author_rule.md.erb` (step 3, step 5's survivor sentence referenced by the new-book rule)
- Modify: `config/mcp/books/admin_usage.md` (line ~33-35, the match decision paragraph)
- Modify: `docs/features/mcp-server.md` (the match-decision tools list, if it enumerates them)
- Test: `test/lib/services/agent_prompts_test.rb`

**Interfaces:**
- Consumes: the tool name `restore_match_decision_link` (Task 3).

- [ ] **Step 1: Write the failing prompt assertions**

In `agent_prompts_test.rb`, for the rendered match-decisions prompt:
- `assert_includes text, "restore_match_decision_link"`
- `assert_includes text, "does not touch the author's VIAF link"` (or the exact phrase you write in step 3; keep the test and the text in step)
- `assert_not_includes text, "DIFFERENT, older book"`
- `assert_not_includes text, "change nothing and skip"`
- `assert_not_includes text, "(permanent:"`

- [ ] **Step 2: Run to see them fail**

Run: `bin/rails test test/lib/services/agent_prompts_test.rb`
Expected: FAIL on the new assertions.

- [ ] **Step 3: Edit the prompt text** (meaning fixed by spec §3, wording free)

- Line 3, the tools sentence: add `restore_match_decision_link`.
- Wikidata/VIAF bullet: replace "(permanent: …)" with what reject does, and that `restore_match_decision_link` undoes it for a link you have shown is this author. Add: rejecting a Wikidata link does not touch the author's VIAF link, so check that one separately and reject it on its own if it is the same wrong person.
- Book match, unmatched: "a DIFFERENT, older book" becomes "a DIFFERENT book (older or newer)". The survivor follows split rule step 5 (the English edition; otherwise the better title, identifiers, lists and rank). Keep `id` = survivor and `source_id` = deleted. Check `first_published_year` after the merge. Review confirmed with the surviving id in the note, even when the decision's own record was the one deleted.
- Mixed-record bullet: replace "If you cannot place some of the books, or the split rule tells you to stop, change nothing and skip…" with two rules. (a) Books you cannot place: judge the link against the person who keeps the record (split rule step 2), make the moves you can verify, confirm or reject the link, and name the unplaced books in the note. (b) When the split rule says stop, or under 20 minutes remain: leave the decision unreviewed, don't skip it.
- Closing skip paragraph: skip only for a fix no tool can make (for example an edition that needs moving). A disputed identity is decided, not skipped.
- Split rule step 3: reject each of the Wikidata and VIAF links that belongs to the person leaving. Rejecting the Wikidata one no longer takes the VIAF one with it.
- `admin_usage.md`: add `restore_match_decision_link` to the tool sentence.

- [ ] **Step 4: Run**

Run: `bin/rails test test/lib/services/agent_prompts_test.rb test/lib/mcp/ && bundle exec standardrb`
Expected: PASS.

- [ ] **Step 5: Commit**

`git commit -m "Match-decisions prompt: restore tool, no skip for mixed records, merge newer duplicates"`

---

### Task 6: Whole-branch verification

- [ ] **Step 1:** `bin/rails test`. Expected: 0 failures, 0 errors, no new warning lines.
- [ ] **Step 2:** `bundle exec standardrb`. Expected: no offenses.
- [ ] **Step 3:** `CI=1 bin/rails zeitwerk:check`. Expected: "All is good!"
- [ ] **Step 4:** Check `docs/manifest.yml`. If the `books-author-enrichment.md` summary mentions the two-way sweep, update it; `test/lint/docs_manifest_test.rb` passes.
- [ ] **Step 5:** PR description includes the post-deploy step: call `restore_match_decision_link` for 578465 (Jack Cheng 55571), 580853 (Rachael Smith 68169) and 577897 (Bob Anderson 48440).
