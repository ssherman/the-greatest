# Goodreads Import Experience, Part 3: The Pages and the Email — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A reader uploads a file, watches a progress bar move and books appear without reloading, and ends on a summary of what was imported, with an optional email when it is done.

**Architecture:** Two read-only query objects, `ImportProgress` and `ImportSummary`, work everything out from the import's own rows, so older imports get the same page. One page, `show`, has two states: importing (polls a small JSON endpoint every 5 seconds) and finished. Nothing about how an import runs changes, except that it sends the reader one email at the end.

**Tech Stack:** Rails 8, ViewComponent, daisyUI 5, Stimulus, Pagy, ActionMailer, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-15-goodreads-import-experience-design.md`, sections "The pages" and "The email". The mockup the owner approved: `/home/shane/dev/the-greatest/.superpowers/brainstorm/1456585-1797379666/content/goodreads-import-flow-v2.html`.

## Global Constraints

- Run Rails and yarn commands from `web-app/`. Use Rails generators. Inside `Services::Books` write `::Books::…` for models.
- **Do not change** how books are matched, created, looked up or saved: nothing under `goodreads_imports/` changes except `start_import.rb`, `validate_upload.rb`, `run_import.rb` (`finish` only), `run_failure.rb` (`give_up` only) and the new files named here.
- Pages use `PageComponent`, `PageHeaderComponent`, `PanelComponent`; books use `Books::CardComponent` in `Books::CardComponent::GRID_CONTAINER_CLASS`. No blue: progress is `progress progress-primary`. No daisyUI v4 classes.
- **The reader is never asked to check, confirm or correct anything.** No "Wrong book?", no status words, no counters of matches.
- Copy in this plan is exact.
- Every page works for the reader's own member imports only; anyone else's is a 404. Responses are not cached.
- Controller tests assert behaviour, not copy or classes. Browser tests cover the flow.
- Do not add tests or code for two things happening in the same instant.
- Before each commit: `bundle exec standardrb` and the task's tests. Before the PR: full `bin/rails test`, `yarn build:all`, and the Playwright spec with port 3000 confirmed to be this worktree's.

## Review Focus

1. An import from before this change, with no stored total and no `shelf_lists`: the summary is right and complete (Task 2).
2. A 32,000-row library: the progress request and the summary page stay under half a second (Tasks 2, 3, 4).
3. The reader signs out, or the session ends, while the page is open: polling stops and nothing flashes or loops (Task 3).
4. An import that fails or is rejected while the page is open: the page turns into the right message by itself (Tasks 3, 4).
5. A phone: the bar, the 12 covers, the lists and long titles fit without sideways scrolling (Tasks 3, 4, 6).

---

### Task 1: Upload page

**Files:**
- Create: `db/migrate/*_add_reader_email_to_books_goodreads_imports.rb`
- Modify: `start_import.rb`, `app/controllers/books/my/goodreads_imports_controller.rb`, `app/views/books/my/goodreads_imports/index.html.erb`, `app/models/books/goodreads_import.rb`
- Test: `start_import_test.rb`, `goodreads_imports_controller_test.rb`, `goodreads_import_test.rb`

**Interfaces — Produces:**
- `books_goodreads_imports`: `total_rows` (integer, null), `email_when_done` (boolean, default false, not null), `emailed_at` (datetime, null). `rows_count` keeps its meaning (set when parsing is finished) and is not touched.
- `StartImport.call(user:, upload:, email_when_done: false)`: stores `total_rows` from the rows `ValidateUpload` already parsed, and `email_when_done` only if the user has an email.
- `GoodreadsImport#total` → `total_rows || rows_count`. `GoodreadsImport#reader_status` → `:importing`, `:finished`, `:stopped` (failed) or `:removed` (rejected).

**The page** (narrow), top to bottom:
- Title "Import from Goodreads"; description "Bring your books, shelves, ratings and reviews with you."
- Panel "1. Download your Goodreads library": "Open the Goodreads export page, click **Export Library**, and save the file when the link appears." Button "Open the Goodreads export page" → `https://www.goodreads.com/review/import`, new tab, `rel="noopener"`.
- Panel "2. Upload the file here": file field; "This can take a while, from a few minutes to a few days for a very big library. You don't have to wait: close the page whenever you like and we'll keep going."; a checkbox, ticked, "Email me at *address* when it's done", left out when the user has no email; button "Import my books". Errors sit next to the file field.
- While an import runs, panel 2 shows "Your library is being imported." with its bar and a "See how it's going" link instead of the form.
- "Earlier imports" (only when there are any): date linked to the import, "484 books", and Importing, Finished, Stopped or Removed. Nothing else.

- [ ] **Step 1: Migration** by generator, with its annotations.
- [ ] **Step 2: Write the failing tests:** `total_rows` is the file's row count before any job runs; the flag is stored when ticked, off when not, and off for a user with no email; imports made by `FinishLegacyImports` keep it off; a refused file keeps its message and 422; `reader_status` for each status and for rejected.
- [ ] **Step 3: Run, see them fail, implement, see them pass. Commit** `Goodreads import: a plainer upload page`.

---

### Task 2: What to show

**Files:**
- Create: `app/lib/services/books/goodreads_imports/import_progress.rb`, `import_summary.rb`
- Test: `import_progress_test.rb`, `import_summary_test.rb`

**Interfaces — Produces** (plain value objects, read-only, no writes):
- `ImportProgress.new(import)`:
  - `total`, `done` (rows no longer pending), `percent` (0–100, whole, rounded down; 100 only when done)
  - `waiting_on_goodreads?`: nothing but Goodreads lookups is left (`verifying`, and rows awaiting Goodreads)
  - `note`: normally "This can take a while. You can close this page and we'll keep going. Books go onto your lists as we find them."; when only lookups are left, "444 books are on your lists. 40 are still being checked with Goodreads, which can take a day or more when it's busy."
  - `newest_books(limit = 12)`: books this import saved most recently, each once, card associations preloaded
- `ImportSummary.new(import)`:
  - `books_count`, `ratings_count`, `reviews_count`, `lists_count`, `already_count`
  - `lists` → `[{list:, books:, added:, new:}]`, biggest first
  - `books` → relation of books in file order, card associations preloaded, for Pagy
  - `missing(limit = 100)` → `[{title:, author:, reason:}]`, and `missing_count`

**The rules**
- Books: distinct books of rows `applied` or `skipped`, through the edition's current book.
- Ratings: of those, books with a row rated above 0. Reviews: with review text. Already: books all of whose rows are `skipped`.
- Lists: the lists the file's shelves lead to, by `ShelfAsks`' keys (default lists by type, others by `shelf_lists` id, else by name for older imports). `books` = the file's books for that shelf, `added` = items this import wrote there (`applied.list_item_ids`) that still exist, `new` = `shelf_lists[key]["created"]`. A list that no longer exists is left out.
- Missing: rows `parked`, `unchecked` or `failed`, by row number. Title and author from the file, else "Row 12". Reasons: parked "Goodreads has no matching page for this book"; unchecked "We couldn't check this book with Goodreads"; failed "This row in the file was blank or damaged".
- Count in SQL. Do not load the rows of a big import into memory, and never select `raw` or `review_body` except for the missing rows shown.

- [ ] **Step 1: Write the failing tests** on one import with: two editions of one book, a rated and an unrated row for it, a text-only review, a book that was already on the lists, a custom shelf, a list the import made and one since deleted, a renamed list, one row each parked, unchecked and failed, one pending. Assert every number and reason literally. Then: the same import without `shelf_lists` and `total_rows` gives the same summary (no "new" marks); file order with a book first seen in row 1 and again in row 9; an import with no rows gives zeros; `percent` is 99, not 100, with one of 484 left.
- [ ] **Step 2: Run, see them fail, implement, see them pass.**
- [ ] **Step 3: Time both** on a 32,000-row import in the test database. Expected: under 300 ms each, without the covers. Say the numbers in the report.
- [ ] **Step 4: Commit** `Goodreads import: what the progress and summary pages show`.

---

### Task 3: Importing

**Files:**
- Create: `app/javascript/controllers/books/goodreads_import_progress_controller.js` (registered in the books manifest), `app/views/books/my/goodreads_imports/_importing.html.erb`
- Modify: controller (`show`, new `progress` and `update`), `show.html.erb`, `config/routes.rb`
- Test: `goodreads_imports_controller_test.rb`

**Interfaces — Produces:**
- `GET /my/goodreads-import/:id/progress` (JSON) → `{finished:, done:, total:, percent:, note:, books_key:, books_html:}`. `finished` is true once the import is no longer in progress. `books_key` is the newest books' ids joined; the page swaps the covers only when it changes.
- `PATCH /my/goodreads-import/:id` with `email_when_done` → 204. 422 when the user has no email or the import is over.

**The page** (wide): title "Importing your Goodreads library"; a panel with "156 of 484 books" and "32%" on one line, the bar, the note, and the email checkbox; then "Just added" with the newest 12 covers, left out until there is one.

**The controller**
- Asks every 5 seconds, only while the tab is visible, and at once when it becomes visible again. One request at a time. Pattern: `ranking_configuration_status_controller.js`.
- Stops on 401, 403, 404 and on a redirect. Keeps trying after anything else.
- When `finished`, `Turbo.visit` to the same address with `action: "replace"`.
- Updates numbers, bar and note in place; the checkbox is outside what it changes. New cards show their list icons (see `mark_user_state_changed` and `user_list_state_controller.js`).
- A separate `sr-only` `role="status"` line gets "156 of 484 books" at most once a minute.
- The checkbox saves when changed; if that fails it goes back and says "That didn't save. Try again."
- Without JavaScript the page still shows the state at the time it was loaded.

The `Refresh` header, `REFRESH_SECONDS` and the blue alert go.

- [ ] **Step 1: Write the failing controller tests:** the JSON for a running import; `finished` for complete, failed and rejected; another reader's import is 404 on all three; signed out is refused; PATCH on and off; PATCH refused without an email and on a finished import; `show` sends no `Refresh` header.
- [ ] **Step 2: Run, see them fail, implement, see them pass. `yarn build:all`.**
- [ ] **Step 3: Commit** `Goodreads import: a progress page that updates itself`.

---

### Task 4: Finished

**Files:**
- Create: `app/views/books/my/goodreads_imports/_finished.html.erb`, `app/components/books/goodreads_imports/list_card_component.rb` (by generator)
- Modify: `show.html.erb`, controller, `config/routes.rb` (`my/goodreads-import/:id/page/:page`), `goodreads_import_row.rb`
- Test: controller test, component test, `goodreads_import_row_test.rb`

**The page** (wide):
- Title "Your Goodreads library is here", "Imported December 15, 2026".
- Totals in one panel: books, ratings, reviews, lists; a zero is left out. Under them, when some were there before: "479 of these were already on your lists."
- "Your lists": a card per list linking to it: name, "439 books", with "26 new" when only some were added, and "New list" for one this import made.
- "2 books we couldn't add": a closed `<details>`, only when there are any; title, author, reason. Past 100: "and 2,020 more rows".
- "Your books": the normal grid, 100 a page, `pagy_path`. Pages after the first show the title, a link back to the summary and the grid only.
- Stopped import: "This import stopped before it finished. We've been told and will look into it. Anything already added is on your lists.", then the same sections.
- Rejected import: "An admin removed the books and reviews this import added to your lists." and nothing else.
- Nothing added at all: the totals and lists are left out, and the "couldn't add" section is open.

`member_status`, `MEMBER_STATUS_LABELS` and their tests go: nothing else uses them.

- [ ] **Step 1: Write the failing tests:** finished, stopped, rejected and empty imports answer 200 with the right books assigned; page 2 works and a page past the end is 404; another reader's is 404; no extra query per card (compare the count for 5 and 50 books); the list card with and without `added` and `new`.
- [ ] **Step 2: Run, see them fail, implement, see them pass.**
- [ ] **Step 3: Commit** `Goodreads import: a summary with your lists and books`.

---

### Task 5: The email

**Files:**
- Create: `app/mailers/goodreads_import_mailer.rb`, its HTML and text views and preview; `app/lib/services/books/goodreads_imports/email_reader.rb`
- Modify: `run_import.rb` (`finish`), `run_failure.rb` (`give_up`)
- Test: mailer test, `email_reader_test.rb`, `run_import_test.rb`, `run_failure_test.rb`

**Interfaces — Produces:** `EmailReader.call(import:)`: sends when `email_when_done`, the user has an email, the import is complete or failed and not rejected, and `emailed_at` is blank. It sets `emailed_at` with a conditional update first, so one import never sends two. An error is logged and never touches the finished import, the approval or the admin email.

- Finished: subject "Your Goodreads library is ready". Body: "Your Goodreads import is done. We added **482 books**, 348 ratings and 12 reviews to your lists." plus, when there are any, "We couldn't add 2 books." and a link "See your library" to the summary.
- Stopped: subject "Your Goodreads import stopped". Body: "Your Goodreads import stopped before it finished. We've been told and will look into it. Anything already added is on your lists." and the link.
- Books branding through `branded_mail(domain: :books, …)`, numbers from `ImportSummary`.

- [ ] **Step 1: Write the failing tests:** sent once for a finished import and once for one that gave up; not sent for a retry, a rejected import, the box off, no email, or an admin's rerun after it was sent; the admin email and approval still happen when sending raises; both bodies have the numbers and the books link.
- [ ] **Step 2: Run, see them fail, implement, see them pass.**
- [ ] **Step 3: Commit** `Goodreads import: an email when it is done`.

---

### Task 6: In a browser, and the docs

**Files:**
- Modify: `e2e/tests/books/account/goodreads-import.spec.ts`, `lib/tasks/e2e.rake` (seed, a step task and cleanup), its rake test, `docs/features/goodreads-import.md`, `docs/manifest.yml`, `docs/launch-todo.md`

- [ ] **Step 1: Playwright.** The seed makes a running import of 4 rows with 1 done; `e2e:goodreads_import_step` finishes one more row, or the whole import. Tests: upload with the box ticked lands on the progress page; the count and bar move after a step **without a reload** (a marker set on `window` survives); the box keeps its state after a reload; after the last step the page becomes the summary by itself, with the right totals, a list link, the closed "couldn't add" section and the grid; the same at 375 px wide with no sideways scrolling.
- [ ] **Step 2: Docs.** "Member import" in the feature doc: the three pages, the numbers' rules, the email. Launch step: one migration; the email needs nothing new; check the Goodreads export address by hand.
- [ ] **Step 3: Full suite, `standardrb`, `yarn build:all`, the Playwright spec.**
- [ ] **Step 4: Commit** `Goodreads import: browser tests and docs for the new pages`.
- [ ] **Step 5: The owner clicks through it** on the temporary database with the 484-book file before the PR merges: upload, progress, summary, email (development writes mail to `tmp/mails`).

## Calls made while planning

- The bar counts rows of the file, not distinct books, so it starts with the right total and always reaches 100%. The summary counts books once.
- The running page asks a small JSON endpoint; no live connection.
- An import that stopped and emailed the reader does not email again if an admin reruns it.
- The numbers on the summary come from the file and the import's rows. Deleting a book from a list later does not change them.
- Pages after the first show only the grid.
