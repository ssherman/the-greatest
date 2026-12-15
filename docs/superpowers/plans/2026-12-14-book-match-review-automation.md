# Book Match Review Automation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stop flagging high-confidence AI book creates, unflag the 660 already flagged, teach the match-decisions Copy prompt to work book matches, and approve finished member Goodreads imports automatically.

**Architecture:** The finder already flags medium, low and fallback decisions when it records them (`finder_base.rb:373`); the two places that force a flag on top (`ResolveEdition#resolve`, `ProcessSubmission#settle`) stop doing so. A one-time service + rake task unflags what the old rule flagged. `Services::AgentPrompts` and its ERB template gain book-match counts and instructions. `RunImport#finish` calls the existing `Approve` service.

**Tech Stack:** Rails 8, Minitest + fixtures + Mocha, rake, ERB prompt templates.

**Spec:** `docs/superpowers/specs/2026-12-14-book-match-review-automation-design.md`

All paths are relative to `web-app/` unless they start with `docs/`. Run commands from `web-app/`. Run tests as `mise exec node@24.22.0 -- bin/rails test …` (the shell's default Node is too old); never two test runs at once in one worktree (they share a test database).

## Global Constraints

- An AI "none of these" is flagged only when the finder flagged it (medium, low or fallback). No code path sets `needs_review: true` on a book-finder decision because the AI said "none of these".
- Unflagging sets `needs_review: false` and never sets `reviewed_at`, `reviewed_by` or `verdict`.
- The unflag task is a dry run unless `APPLY=1`.
- Auto-approval: `config.x.goodreads_imports.auto_approve`, default `true`; member imports only; a failed approval is logged and never fails the import; the admin email still goes out.
- Prompt counts count `MatchDecision.needing_review.where(verify: false)`, as the existing counts do.
- Lint `bundle exec standardrb`; Minitest 6 (`assert_nil`, never `assert_equal nil`); public repo (no names or emails in code, docs or commits).

## Review Focus

1. A **medium-confidence** AI "none of these" is still flagged, in both the Goodreads import and a book request. Tests in Task 1.
2. The unflag touches **only** pending, unreviewed, `unmatched`/`ai`/`high` decisions of `DataImporters::Books::Book::Finder`: never a matched, medium, low, fallback, reviewed or other-finder decision. Test in Task 2.
3. Auto-approval never approves a **failed** import or a **legacy replay**, and an `Approve` that **raises** leaves the import `complete` and pending without failing the job. Tests in Task 4.
4. The prompt's book counts **exclude** `verify: true` and reviewed decisions. Test in Task 3.
5. The prompt names only **tools that exist** in the admin MCP catalog. Test in Task 3.

---

### Task 1: Stop forcing a flag on AI creates

**Files:**
- Modify: `app/lib/services/books/goodreads_imports/resolve_edition.rb` (line 74 and the class comment's step 3, lines ~14-23)
- Modify: `app/lib/services/books/book_submissions/process_submission.rb` (line 137; keep `flagged`/`keep_flag` working off the finder's flag)
- Test: `test/lib/services/books/goodreads_imports/resolve_edition_test.rb`, `test/lib/services/books/book_submissions/process_submission_test.rb`

**Interfaces:** Produces nothing new. Behaviour: the persisted decision's `needs_review` is whatever the finder recorded.

- [ ] **Step 1: Rewrite and add the tests.** In `resolve_edition_test.rb`, rename `"an AI 'none of these' creates a book and flags it; it never takes the top search hit"` to `"a confident AI 'none of these' creates a book unflagged; it never takes the top search hit"` and assert `refute edition.match_decision.needs_review` (it stubs `confidence: "high"` by default). Add `"a medium-confidence AI 'none of these' creates a book and stays flagged"` using the existing test's setup with `stub_matching_ai(selected_index: 0, confidence: "medium")` and assert `assert edition.match_decision.needs_review`. In `process_submission_test.rb`, rename `"an AI that found none of the candidates is flagged for review, as a Goodreads import flags it"` to `"a confident AI that found none of the candidates is not flagged"` with `finder_match(subject: submission, decided_by: :ai, confidence: :high, needs_review: false)` and `refute match.decision.reload.needs_review?`; add `"a medium-confidence AI that found none of the candidates keeps the finder's flag"` with `confidence: :medium, needs_review: true` and `assert match.decision.reload.needs_review?` plus `assert submission.reload.created_book`.

- [ ] **Step 2: Run to verify the new expectations fail**

Run: `mise exec node@24.22.0 -- bin/rails test test/lib/services/books/goodreads_imports/resolve_edition_test.rb test/lib/services/books/book_submissions/process_submission_test.rb`
Expected: the two "confident … not flagged" tests FAIL; the rest pass.

- [ ] **Step 3: Delete the two forced-flag lines** (`resolve_edition.rb:74`, `process_submission.rb:137`). Update the class comment in `ResolveEdition` so step 3 no longer says an AI "none of these" is flagged here (it is flagged only when the finder flagged it). Check `ProcessSubmission` still reads `flagged = match.decision&.needs_review?` and calls `keep_flag` for a flagged decision.

- [ ] **Step 4: Run to verify they pass**, same command. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/lib/services/books/goodreads_imports/resolve_edition.rb app/lib/services/books/book_submissions/process_submission.rb test/lib/services/books/goodreads_imports/resolve_edition_test.rb test/lib/services/books/book_submissions/process_submission_test.rb
git commit -m "Flag an AI book create only when the finder flagged it"
```

### Task 2: One-time unflag of confident creates

**Files:**
- Create: `app/lib/services/match_decisions/unflag_confident_creates.rb`
- Create: `lib/tasks/books/match_decisions.rake`
- Test: `test/lib/services/match_decisions/unflag_confident_creates_test.rb`, `test/lib/tasks/books_match_decisions_rake_test.rb` (load one rake file, as `test/lib/tasks/books_goodreads_rake_test.rb` does)

**Interfaces:**
- Produces: `Services::MatchDecisions::UnflagConfidentCreates.call(apply: false) -> Result` with `Result = Struct.new(:success?, :data, :errors, keyword_init: true)` and `data = {total: Integer, by_subject: Hash{String => Integer}, applied: Boolean}`.
- Produces: rake task `books:match_decisions:unflag_confident_creates`, desc "Unflag high-confidence AI book creates (never marks them reviewed). Dry run unless APPLY=1".

- [ ] **Step 1: Write the failing service tests**

```ruby
test "dry run counts confident creates by subject and changes nothing"
  # create: target = {finder: "DataImporters::Books::Book::Finder", outcome: :unmatched, decided_by: :ai, confidence: :high, needs_review: true, verify: false}
  # one with subject a Books::BookSubmission fixture, one with a Books::GoodreadsEdition (use the goodreads import helper)
  # assert_equal [2, {"Books::BookSubmission" => 1, "Books::GoodreadsEdition" => 1}, false] , [data[:total], data[:by_subject], data[:applied]]
  # both still needs_review
test "apply unflags them and never marks them reviewed"
  # assert_equal [false, nil, nil, nil], [d.needs_review, d.reviewed_at, d.reviewed_by_id, d.verdict] for each
test "leaves every other flagged decision alone"
  # flagged and untouched after apply: matched/ai/medium; unmatched/ai/medium; unmatched/ai/low; unmatched/fallback/low;
  # unmatched/ai/high already reviewed (reviewed_at set); unmatched/ai/high of DataImporters::Books::Author::Finder
```

Write each out in full.

- [ ] **Step 2: Write the failing rake test:** invoking the task prints `DRY RUN`, the total and one line per subject type; with `APPLY=1` (save and restore the previous `ENV["APPLY"]` in `ensure`) it calls the service with `apply: true` (Mocha `expects(:call).with(apply: true)`).

- [ ] **Step 3: Run to verify they fail**

Run: `mise exec node@24.22.0 -- bin/rails test test/lib/services/match_decisions/unflag_confident_creates_test.rb test/lib/tasks/books_match_decisions_rake_test.rb`
Expected: FAIL (uninitialized constant / task not defined).

- [ ] **Step 4: Implement.** Scope: `MatchDecision.needing_review.where(finder: "DataImporters::Books::Book::Finder", outcome: :unmatched, decided_by: :ai, confidence: :high)`. Apply with one `update_all(needs_review: false, updated_at: Time.current)`. The rake task follows `books:authors:clear_decision_queue` in `lib/tasks/books/authors.rake` (prints, aborts on failure).

- [ ] **Step 5: Run to verify they pass**, same command. Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add app/lib/services/match_decisions/unflag_confident_creates.rb lib/tasks/books/match_decisions.rake test/lib/services/match_decisions/unflag_confident_creates_test.rb test/lib/tasks/books_match_decisions_rake_test.rb
git commit -m "Add a one-time task that unflags high-confidence AI book creates"
```

### Task 3: Book matches in the match-decisions Copy prompt

**Files:**
- Modify: `app/lib/services/agent_prompts.rb` (the `:match_decisions` locals)
- Modify: `config/mcp/books/prompts/match_decisions.md.erb`
- Test: `test/lib/services/agent_prompts_test.rb`

**Interfaces:** Produces template locals `pending_book_matched` and `pending_book_created` (Integers): `MatchDecision.needing_review.where(verify: false, finder: "DataImporters::Books::Book::Finder")` split by `outcome` matched / unmatched.

- [ ] **Step 1: Write the failing tests**

```ruby
test "match decisions counts pending book matches and creates"
  # scope = MatchDecision.needing_review.where(verify: false, finder: "DataImporters::Books::Book::Finder")
  # assert_includes prompt, "#{scope.where(outcome: :matched).count} pending book match decisions"
  # assert_includes prompt, "#{scope.where(outcome: :unmatched).count} pending new-book decisions"
test "book counts exclude verify and reviewed decisions"
  # same shape as the existing "match decisions counts only decisions needing review with verify hidden" test, on the book finder, matched outcome
test "match decisions tells the agent how to work book matches with tools that exist"
  # tools = ::Mcp::Catalog.for(document: :admin, domain: :books).operations.map(&:tool_name)
  # %w[search_admin_books get_admin_book find_by_identifier merge_book review_match_decision].each { |t| assert_includes prompt, t; assert_includes tools, t }
  # assert_includes prompt, "entity: book"
  # assert_includes prompt, "Work through all four kinds"
```

- [ ] **Step 2: Run to verify they fail**

Run: `mise exec node@24.22.0 -- bin/rails test test/lib/services/agent_prompts_test.rb`
Expected: the three new tests FAIL.

- [ ] **Step 3: Implement.** In the template, the opening sentence lists the two book counts alongside the existing three, says "Work through all four kinds", and adds `book` to the `entity` filters it names. Add these two bullets after the author-match bullets (exact copy):

```
- Book match, unmatched (a new book was created): look for a book already in the catalogue that is the same work, using search_admin_books, find_by_identifier with the query's ISBN or Goodreads id, and get_admin_book. If one exists, merge the new book into it with merge_book (a dry run first, then the merge, no need to ask), then review confirmed with the surviving book id in the note. Otherwise review confirmed.
- Book match, matched to an existing book: check that the linked book is the same work (title, authors, year). Another edition or a translation of the same work counts as the same work. If it is right, review confirmed. If it is wrong, review rejected with a note naming the correct book id, or "not in the catalogue", and change nothing else: there is no tool yet to move the edition.
```

Add "Work the oldest first." after the kinds. Before writing the rejected-verdict copy, check whether a `rejected` verdict on a book-finder decision has side effects (search `RejectedRecords` and `verdict` usage under `app/lib/data_importers/`); if it does, add one sentence to the matched bullet saying what it does, and say so in your report.

- [ ] **Step 4: Run to verify they pass**, same command. Expected: PASS (all tests in the file).

- [ ] **Step 5: Commit**

```bash
git add app/lib/services/agent_prompts.rb config/mcp/books/prompts/match_decisions.md.erb test/lib/services/agent_prompts_test.rb
git commit -m "Match-decisions Copy prompt covers book matches"
```

### Task 4: Approve finished member imports automatically

**Files:**
- Modify: `config/initializers/goodreads_imports.rb` (add `auto_approve: true` with a one-line comment)
- Modify: `app/lib/services/books/goodreads_imports/run_import.rb` (`finish`, after `notify`)
- Test: `test/lib/services/books/goodreads_imports/run_import_test.rb`

**Interfaces:** Consumes `Services::Books::GoodreadsImports::Approve.call(import:, reviewer: nil) -> Result`.

- [ ] **Step 1: Write the failing tests** (use the file's existing setup for a completing member import)

```ruby
test "a finished member import is approved automatically"
  # after the run: assert_equal ["complete", "approved"], [import.status, import.review_status]; assert_nil import.reviewed_by
test "auto-approval is off when the config says so"
  # with Rails.application.config.x.goodreads_imports.auto_approve = false (restore in ensure): review_status "pending"
test "a failed import is not approved"
  # the existing unreadable-file setup: assert_equal ["failed", "pending"], [...]
test "a legacy replay import is not approved by the run"
  # replay import completes: review_status "pending"; Approve never called (Mocha .expects(:call).never)
test "an approval that raises leaves the import complete and pending and the run succeeds"
  # Services::Books::GoodreadsImports::Approve.stubs(:call).raises(StandardError, "boom")
  # result succeeds; assert_equal ["complete", "pending"], [...]; the admin email was still enqueued
```

- [ ] **Step 2: Run to verify they fail**

Run: `mise exec node@24.22.0 -- bin/rails test test/lib/services/books/goodreads_imports/run_import_test.rb`
Expected: the first and last new tests FAIL.

- [ ] **Step 3: Implement** a private `auto_approve` called from `finish` after `notify`: return unless `@import.member?` and the config flag; call `Approve.call(import: @import, reviewer: nil)`; log `result.errors` when it fails; `rescue => e` logs `"#{self.class.name}: auto-approval of Goodreads import #{@import.id} failed: #{e.class}: #{e.message}"` and returns. Not called from `fail!`.

- [ ] **Step 4: Run to verify they pass**, same command. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add config/initializers/goodreads_imports.rb app/lib/services/books/goodreads_imports/run_import.rb test/lib/services/books/goodreads_imports/run_import_test.rb
git commit -m "Approve finished member Goodreads imports automatically"
```

### Task 5: Docs and full verification

**Files:** the feature docs `docs/manifest.yml` lists for the Goodreads import, user-added books and match decisions (grep `docs/features/` for "flagged", "always flagged", "approve"). Update what each says about flagging, approval and the Copy prompt; add the unflag task under the Goodreads import or match-decisions doc. Update manifest summaries only if they no longer match.

- [ ] **Step 1: Update the docs.**
- [ ] **Step 2: Full suite and lint.** Run: `mise exec node@24.22.0 -- bin/rails test` and `bundle exec standardrb`. Expected: 0 failures, 0 errors, no new warning lines; standardrb clean.
- [ ] **Step 3: Commit**

```bash
git add docs/
git commit -m "Document book match review automation"
```
