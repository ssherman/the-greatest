# Quiet Book-Merge Author Warnings Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A book merge warns about untransferred authors/credits only when a source author (credit: author + role) is genuinely absent from the survivor, and the warning names each one.

**Architecture:** `Books::Book::Merger` computes the genuinely-dropped records and exposes them in `stats`; `Services::Books::AdminMerge` (API/MCP) and `Actions::Admin::Books::MergeBook` (web admin) render them. The transfer gate itself is unchanged.

**Tech Stack:** Rails 8, Minitest + fixtures + Mocha.

**Spec:** `docs/superpowers/specs/2026-11-27-quiet-book-merge-warnings-design.md`

## Global Constraints

- Run Rails commands from `web-app/`. Lint with `bundle exec standardrb`, never `bin/rubocop`.
- Warning codes stay exactly `book_authors_not_transferred` and `credits_not_transferred` (the book-submission merge paths and the OpenAPI enum pass them through).
- The gate does not change: nothing transfers onto a survivor that already has authors (or credits).
- The `merge_book` MCP description must still contain "did not transfer", "report its `warnings`" and "a dry run never has warnings" (`test/lib/mcp/admin_catalog_test.rb:128-131`).
- Minitest 6: use `assert_empty`/`assert_nil`, never `assert_equal nil, x`.

## Review Focus

1. Same author on both books under a different credit role (source editor, survivor translator) — must still count as dropped. Test in Task 1.
2. Source has the survivor's author plus one new co-author — count 1, only the new one named. Test in Task 1.
3. Survivor has no authors (transfer path) — dropped list is empty, not missing, so renderers never see `nil`. Test in Task 1.
4. Several dropped authors — the detail lists every one, in source position order. Test in Task 2.
5. Source has no authors at all while survivor does — count 0, no warning. Covered by Task 1's "already on the target" shape; no separate test.

---

### Task 1: Merger counts only genuinely-dropped authors and credits

**Files:**
- Modify: `web-app/app/lib/books/book/merger.rb` (`merge_book_authors`, `merge_credits`, ~lines 530-566; update the comment above `merge_book_authors`)
- Test: `web-app/test/lib/books/book/merger_test.rb` (~lines 800-860)

**Interfaces:**
- Produces, always set after a successful merge:
  - `stats[:book_authors_not_transferred]` → `Integer` — count of source book_authors whose `author_id` is not on the target (0 when transferred).
  - `stats[:dropped_authors]` → `Array<Hash>` of `{id: Integer, name: String}`, source position order; `[]` when none.
  - `stats[:credits_not_transferred]` → `Integer` — count of source credits whose `[author_id, role]` pair is not on the target.
  - `stats[:dropped_credits]` → `Array<Hash>` of `{id: Integer, name: String, role: String}` (`id`/`name` are the author's; `role` is the enum string, e.g. `"editor"`), source position order; `[]` when none.

- [ ] **Step 1: Update and add tests in `merger_test.rb`** (in the block where `@target = war_and_peace` has tolstoy)

  - `"does not transfer authors when the target already has one"`: additionally `assert_equal [{id: books_authors(:king).id, name: books_authors(:king).name}], merger.stats[:dropped_authors]`.
  - New `"an author already on the target is not counted as dropped"`: source gets `BookAuthor` tolstoy → `assert_equal 0, stats[:book_authors_not_transferred]`, `assert_empty stats[:dropped_authors]`, target authors still `[tolstoy]`.
  - New `"only authors missing from the target are counted as dropped"`: source gets tolstoy (position 1) and king (position 2) → count `1`, dropped `[{id: king.id, name: king.name}]`.
  - New `"a transfer leaves nothing dropped"`: use the existing "transfers ... when the target has none" setup shape (target `crime_and_punishment`, source `got` with king) → `assert_empty stats[:dropped_authors]`, count `0`.
  - `"does not transfer credits when the target already has one"`: additionally `assert_equal [{id: tolstoy.id, name: tolstoy.name, role: "editor"}], merger.stats[:dropped_credits]`.
  - New `"a credit already on the target is not counted as dropped"`: garnett translator on both → count `0`, `assert_empty stats[:dropped_credits]`.
  - New `"the same author in a different credit role is counted as dropped"`: garnett translator on target, garnett editor on source → count `1`, dropped `[{id: garnett.id, name: garnett.name, role: "editor"}]`.

- [ ] **Step 2: Run, expect failures**

  Run: `cd web-app && bin/rails test test/lib/books/book/merger_test.rb`
  Expected: the new/updated tests FAIL (`dropped_authors` nil; count 1 where 0 expected).

- [ ] **Step 3: Implement in `merger.rb`**

  In the `@target_had_authors` branch, compare `source_book.book_authors.includes(:author).order(:position)` against `target_book.book_authors.pluck(:author_id)`; the rows whose author is absent become `dropped_authors` and their count. Credits: same, keyed on `[author_id, role]` from `target_book.credits.pluck(:author_id, :role)` (pluck returns the enum string, matching `credit.role`). Set both `dropped_*` keys to `[]` on the transfer path. Nothing earlier in `merge_all_associations` touches book_authors or credits, so computing inside these methods reads pre-write state. Update the method comment: the warning now means "a person on the duplicate is not on the survivor."

- [ ] **Step 4: Run, expect pass**

  Run: `cd web-app && bin/rails test test/lib/books/book/merger_test.rb`
  Expected: PASS, 0 failures.

- [ ] **Step 5: Commit**

  ```bash
  git add web-app/app/lib/books/book/merger.rb web-app/test/lib/books/book/merger_test.rb
  git commit -m "Book merger: count only authors and credits the survivor lacks"
  ```

### Task 2: API/MCP warnings name the dropped records

**Files:**
- Modify: `web-app/app/lib/services/books/admin_merge.rb` (`warnings_for`)
- Modify: `web-app/config/api/v1/admin_openapi.yaml` (`mergeBook` `x-mcp.description`, ~line 3614)
- Test: `web-app/test/lib/services/books/admin_merge_test.rb` (~lines 81-95)

**Interfaces:**
- Consumes: Task 1's `stats[:book_authors_not_transferred]`, `stats[:dropped_authors]`, `stats[:credits_not_transferred]`, `stats[:dropped_credits]`.
- Produces: warnings `{code: "book_authors_not_transferred" | "credits_not_transferred", detail: String}` — shape unchanged, detail text new.

- [ ] **Step 1: Replace the test `"untransferred authors and credits become warnings"`**

  Stub stats `book_authors_not_transferred: 2, dropped_authors: [{id: 11, name: "Stephen King"}, {id: 12, name: "Peter Straub"}], credits_not_transferred: 1, dropped_credits: [{id: 13, name: "Constance Garnett", role: "translator"}]` and assert exactly:

  ```ruby
  [
    {code: "book_authors_not_transferred",
     detail: "2 author(s) on the duplicate are not on the surviving book and did not transfer: Stephen King (author 11); Peter Straub (author 12). Each is either a duplicate author record (merge it into the survivor's author with merge_author) or a co-author missing from the survivor (add it with add_book_author)."},
    {code: "credits_not_transferred",
     detail: "1 credit(s) on the duplicate are not on the surviving book and did not transfer: Constance Garnett as translator (author 13). Each is either a duplicate author record (merge it with merge_author) or a credit missing from the survivor."}
  ]
  ```

  Update `"zero counts produce no warning"` to also stub `dropped_authors: [], dropped_credits: []`.

- [ ] **Step 2: Run, expect failure**

  Run: `cd web-app && bin/rails test test/lib/services/books/admin_merge_test.rb`
  Expected: FAIL on the detail strings.

- [ ] **Step 3: Implement `warnings_for`** to build those exact strings from the `dropped_*` lists (names joined with `"; "`). Keep the `count.positive?` guard.

- [ ] **Step 4: Update the `mergeBook` x-mcp description** so the warnings sentence reads that they "name each source author or credit that did not transfer because it is not on the surviving book (a duplicate author record or a missing co-author)". Keep the "report its `warnings`" and "a dry run never has warnings" phrases. Also update the REST `description` if it describes the same warning.

- [ ] **Step 5: Run, expect pass**

  Run: `cd web-app && bin/rails test test/lib/services/books/admin_merge_test.rb test/lib/mcp/admin_catalog_test.rb test/lib/services/books/book_submissions/ test/controllers/api/v1/admin/`
  Expected: PASS.

- [ ] **Step 6: Commit**

  ```bash
  git add web-app/app/lib/services/books/admin_merge.rb web-app/config/api/v1/admin_openapi.yaml web-app/test/lib/services/books/admin_merge_test.rb
  git commit -m "Admin merge API: name the authors and credits a book merge dropped"
  ```

### Task 3: Web admin merge message names the dropped records

**Files:**
- Modify: `web-app/app/lib/actions/admin/books/merge_book.rb` (`not_transferred_note`)
- Test: `web-app/test/lib/actions/admin/books/merge_book_test.rb` (~lines 74-87)

**Interfaces:**
- Consumes: Task 1's `stats[:dropped_authors]`, `stats[:dropped_credits]`.

- [ ] **Step 1: Update tests**

  - `"names what the authors gate left behind"` (king on source, tolstoy on target): `assert_match "The duplicate's author #{king.name} (ID: #{king.id}) is not on this book and did not transfer.", result.message`.
  - New `"says nothing when the duplicate's author is already on this book"`: tolstoy on source → `assert result.success?`, `assert_no_match(/did not transfer/, result.message)`.

- [ ] **Step 2: Run, expect failure**

  Run: `cd web-app && bin/rails test test/lib/actions/admin/books/merge_book_test.rb`
  Expected: FAIL on the message.

- [ ] **Step 3: Implement `not_transferred_note`** from `dropped_authors`/`dropped_credits`: `"The duplicate's author(s) <Name (ID: n)>, ... and credit(s) <Name (role, ID: n)>, ... is/are not on this book and did not transfer."` — singular "author"/"credit"/"is" for one record, as in the test; returns `""` when both lists are empty.

- [ ] **Step 4: Run full suite and lint**

  Run: `cd web-app && bin/rails test && bundle exec standardrb`
  Expected: 0 failures, 0 errors, no new warning lines; standardrb clean.

- [ ] **Step 5: Commit**

  ```bash
  git add web-app/app/lib/actions/admin/books/merge_book.rb web-app/test/lib/actions/admin/books/merge_book_test.rb
  git commit -m "Admin merge UI: name the authors and credits a book merge dropped"
  ```
