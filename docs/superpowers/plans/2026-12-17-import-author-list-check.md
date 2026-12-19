# Import Author List Check Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Before an import, a book request or the list wizard creates a book, an AI compares it with the books we already hold by that author, and a sure match uses the existing book instead.

**Architecture:** One new step at the end of the books finder's decision, run only when the finder is about to answer "not in the catalogue" and the call is not a `verify` run. It reuses the author check's `BookList` and its line format, and asks one new AI question. A high-confidence answer becomes the finder's match. Anything else leaves the finder's answer as it was; the new book then makes its author due for the author check already in production, which raises the pair.

**Tech Stack:** Rails 8.1, the `DataImporters` finder, OpenAI structured output through `Services::Ai::Tasks::BaseTask`, Minitest 6 + fixtures + Mocha.

**Spec:** `docs/superpowers/specs/2026-12-16-author-duplicate-checks-design.md`, section 6, as amended on 2026-12-17 ("How the pair is raised", "Where it runs").

## Global Constraints

- Rails commands run from `web-app/`. Lint: `bundle exec standardrb`. Never run brakeman. Never commit to `main`; do not push or open a PR without Shane's word.
- No migration. Never run a destructive command against the development database.
- The step runs only when the finder's own answer is unmatched, was not a fallback, and the call was made without `verify`.
- Only `high` confidence matches. `medium` and `low` leave the finder's decision exactly as it was: same outcome, confidence, `decided_by`, reason and `needs_review`. The list wizard creates a book by itself only when a rule decided and nothing needs review, and two agent queues must not get the same question.
- A failed or unusable AI answer becomes `Decision.fallback`, because every caller already stops on one. Nothing is created on a guess.
- Nothing here merges, creates or edits a book or an author, and nothing raises a pair.
- Placeholder and place authors (`Services::Books::Authors::AuthorKind.kind(author) != :person`) are never used.
- No query per book when reading a list.
- Inside `Services::` and `DataImporters::`, root-anchor models: `::Books::Book`.
- Minitest 6: `assert_nil`. Stub every AI call. A clean run prints no new warnings.

## Review Focus

1. **A query that names only a placeholder author** ("Unknown", "Various"): no AI call, and the finder's answer is unchanged. Test in Task 2.
2. **An identifier-only query** (no title): no AI call. Test in Task 2.
3. **The AI names a book that is gone by the time the answer arrives** (merged by an agent): treated as no match, never an error. Test in Task 2.
4. **An adaptation matched to its source** ("Dune: The Graphic Novel" against "Dune"): refused by the finder's `incompatible?` rule whatever the AI says. Test in Task 3.
5. **An author with thousands of books**: the list is capped and the call still made. Test in Task 2.

## File Structure

| File (under `web-app/`) | Responsibility |
|---|---|
| `app/lib/services/books/author_duplicates/book_line.rb` | One book as a line of text for an AI (moved out of `CompareBooks`) |
| `app/lib/services/ai/tasks/books/same_work_in_list_task.rb` | The AI question: which book in this list is the incoming one? |
| `app/lib/services/books/author_duplicates/incoming_book.rb` | Finds the author's books and asks |
| `app/lib/data_importers/finder_base.rb`, `books/book/finder.rb`, `match.rb` | The step in the finder |
| `app/lib/services/books/author_duplicates/evaluate_incoming.rb` | Scoring against the saved cases |

## Before Task 1

- [ ] `git fetch origin && git merge origin/main`. The five gitignored files are already in this worktree.
- [ ] `bin/rails test test/lib/data_importers test/lib/services/books/author_duplicates` passes before any change.

---

### Task 1: The question

**Files:**
- Create: `app/lib/services/books/author_duplicates/book_line.rb`, `app/lib/services/ai/tasks/books/same_work_in_list_task.rb`
- Modify: `app/lib/services/books/author_duplicates/compare_books.rb` (its private `book_line` and `MAX_ALTERNATES` move to `BookLine`)
- Test: `test/lib/services/books/author_duplicates/book_line_test.rb`, `test/lib/services/ai/tasks/books/same_work_in_list_task_test.rb`

**Interfaces:**
- Produces `BookLine.call(entry) -> String` for a `BookList::Entry`, the exact text `CompareBooks#book_line` builds today, without the number.
- Produces `SameWorkInListTask.new(incoming:, author_names:, book_lines:, parent: nil)`; `incoming` is one line of text. Result `data: {number: Integer | nil, confidence: String, reason: String}`. A number outside `1..book_lines.size`, or an unknown confidence, is a failure. `fast` role.

- [ ] **Step 1: Write the failing tests**

`book_line_test.rb`: title and subtitle joined; at most 10 alternate titles; year, `collection` and `ranked` appear only when set. `compare_books_test.rb` must pass unchanged.

`same_work_in_list_task_test.rb`, following `group_same_books_task_test.rb`: the prompt holds the incoming line, the author names and the numbered list; a null number with any confidence succeeds; number 0, a number past the end and an unknown confidence each fail; the schema has `number` (nullable), `confidence`, `reason`.

- [ ] **Step 2: Run them.** Expected: FAIL, uninitialized constants.

- [ ] **Step 3: Implement.** The system message, verbatim (Task 4 may tune it):

```text
You are checking a book catalogue before a new record is added. You are given one incoming book and the numbered list of every book we already hold by its author. Say which book in the list, if any, is the same work as the incoming one.
The list and the incoming title may be in different languages. Translate the titles and use what you know of this author's works: a translation and its original are the same work, even when the translated title is nothing like the original.
Same work: a translation, a retitled edition, another spelling or transliteration, the same title with and without a descriptive subtitle.
Not the same work:
- a collection, omnibus or box set and a work inside it;
- one volume, part or issue and another, or the whole. The translation of a first volume may carry its own title: it is still only that volume;
- a single story, poem or play and the collection named after it;
- two collections or anthologies that only have similar titles;
- an adaptation, graphic novel, study guide, summary or abridgement and its source;
- a book and its sequel.
Most incoming books are new: answer null unless one book in the list is the same work.
Before you answer with a number, name the original work to yourself. If you cannot, or two books in the list could be it, answer null or give "low".
A wrong match puts a reader's book on the wrong record. Give "high" only when you know it is the same work, "medium" when it is likely, "low" when you are guessing. Give a one-sentence reason naming the original title.
```

- [ ] **Step 4: Run** `bin/rails test test/lib/services/books/author_duplicates test/lib/services/ai/tasks/books`. Expected: PASS.

- [ ] **Step 5: Commit**: `Import author list check: the question`

---

### Task 2: Find the author's books and ask

**Files:**
- Create: `app/lib/services/books/author_duplicates/incoming_book.rb`
- Test: `test/lib/services/books/author_duplicates/incoming_book_test.rb`

**Interfaces:**
- Consumes: `BookList.call(author_ids) -> [Entry]`, `BookLine.call(entry)`, `SameWorkInListTask`.
- Produces `IncomingBook.call(title:, subtitle: nil, author_names:, year: nil, exclude_ids: [], parent: nil, task_class: SameWorkInListTask) -> Result`.
  - `data: {asked: false}` when there was nothing to ask.
  - `data: {asked: true, book: ::Books::Book | nil, confidence:, reason:, ai_chat:}` otherwise. `book` is nil when the AI named none or the book it named no longer exists.
  - `success?` false, with the error, when the AI call failed.
- `IncomingBook::MAX_AUTHORS = 30`, `IncomingBook::MAX_BOOKS = 400`.

- [ ] **Step 1: Write the failing tests**, with a fake task class that records its arguments, as in `find_author_duplicates_test.rb`:
- `asks about the books of every author record sharing the name`: two `Jane Quill` records; both records' books are in the lines.
- `a name key match, not a surname match`: "J. Quill" does not find "Jane Quill"; "J.D. Quill" finds "J. D. Quill".
- `nothing to ask`, one test each, and the task is never built: no title; no author names; no author of ours with that name; only placeholder or place authors; every book excluded.
- `exclude_ids are left out of the list`.
- `provisional books and books being rebuilt are left out` (this is `BookList`'s rule; assert it once here).
- `maps the number back to the book`, and passes confidence, reason and chat through.
- `a book deleted before the answer is read is no match`: the fake task destroys it inside `call`; `book` is nil and the result succeeds.
- `a failed call fails`.
- `caps the list at 400, ranked books first, and still asks`.
- `uses at most 30 author records, those with the most books`.
- `the incoming line`: title and subtitle joined, then the year when given.

- [ ] **Step 2: Run them.** Expected: FAIL, uninitialized constant.

- [ ] **Step 3: Implement.** Authors: `::Books::Author.catalog` whose `name_keys` overlap `Services::Text::PersonNameKey.all(author_names)`, persons only. One query for the authors, one count for the cap, then `BookList`.

- [ ] **Step 4: Run** `bin/rails test test/lib/services/books/author_duplicates/incoming_book_test.rb`. Expected: PASS.

- [ ] **Step 5: Commit**: `Import author list check: find the author's books and ask`

---

### Task 3: The step in the finder

**Files:**
- Modify: `app/lib/data_importers/finder_base.rb`, `app/lib/data_importers/books/book/finder.rb`, `app/lib/data_importers/match.rb`, `app/lib/services/books/goodreads_imports/resolve_edition.rb`
- Test: `test/lib/data_importers/books/book/finder_test.rb`, `test/lib/data_importers/finder_base_test.rb`, `test/lib/data_importers/match_test.rb`, `test/lib/services/books/goodreads_imports/resolve_edition_test.rb`, `test/lib/services/lists/wizard/core/outcome_test.rb`

**Interfaces:**
- Consumes: `IncomingBook.call(...)` from Task 2.
- Produces in `FinderBase`: a protected hook `second_look(run)`, called from `call` between `decide(run)` and `record(run)`, default no-op. `Run` gains `ai_calls` (Integer, counted in `decide` and by the hook).
- Produces `Match#ai_calls -> Integer` (0 when not set).
- Produces in `Books::Book::Finder`: `second_look(run)` as specified below.

- [ ] **Step 1: Write the failing tests** in `finder_test.rb`. Helper `stub_author_list(book: nil, confidence: "high", asked: true, success: true)` stubs `IncomingBook.call`.

When it runs:
- `asks when a rule found no candidates`, and passes the query's title, subtitle, author names and year.
- `asks when the finder's AI said none`, and `exclude_ids` are the local candidates that AI was shown.
- `does not ask`: when the finder matched; on a fallback; with `verify: true`; and `exclude:` adds its record to `exclude_ids`.

What it does:
- `high matches the book`: outcome matched, record X, confidence high, `decided_by` ai, `needs_review` false, `selected_index` nil or X's place among the candidates, the reason starts `Same work as a book we hold by this author:`, and the decision's chat is the author list's.
- `medium leaves the decision as it was`: outcome, confidence, `decided_by`, reason and `needs_review` equal those of the same call with `asked: false`; X is added to the decision's `candidates` with source `author_list` and evidence `author_list_confidence` and `author_list_reason`. The same for low.
- `none changes nothing`, and adds no candidate.
- `a failed call is a fallback`: unmatched, low, `decided_by` fallback, `needs_review` true.
- `an adaptation is never matched to its source`: query "Dune: The Graphic Novel", the stub answers high for "Dune": the decision is unchanged.
- `a rule's external accept survives a medium answer`: rule 5's `external` is still on the match.
- `counts the calls`: `match.ai_calls` is 0 for a rule with nothing asked, 1 when only the author list was asked, 2 when the finder's AI and the author list both ran.

`finder_base_test.rb`: the default hook does nothing, for a finder that does not override it. `resolve_edition_test.rb`: the import's `ai_calls_count` rises by `match.ai_calls`. `outcome_test.rb`: a match built as "matched, high, ai, not flagged" is in the `matched` bucket; an unmatched rule decision with an accepted external and an extra `author_list` candidate is still `create`.

- [ ] **Step 2: Run them.** Expected: FAIL.

- [ ] **Step 3: Implement.** In the books finder:

```text
second_look(run):
  return unless run.decision.outcome == :unmatched
  return if run.decision.decided_by == :fallback or run.verify
  exclude = ids of local candidates the finder's AI was shown (the first MAX_AI_CANDIDATES, only when decided_by == :ai)
            + run.exclude's id + excluded_ids
  result = IncomingBook.call(query fields, exclude_ids: exclude, parent: run.subject)
  failed            -> run.decision = Decision.fallback("author list check failed: <error>")
  not asked, no book -> leave everything
  count the call; keep its chat when the finder had none
  book refused by incompatible? -> leave everything
  high   -> run.decision = matched, record book, confidence :high, decided_by :ai, keep the old decision's
            duplicate_pairs; the chat becomes the author list's
  else   -> append a Candidate(record: book, sources: [:author_list], evidence: confidence and reason)
```

`ResolveEdition` adds `match.ai_calls` when it is positive, and keeps today's count for a match that carries none.

- [ ] **Step 4: Run** `bin/rails test test/lib/data_importers test/lib/services/books/goodreads_imports test/lib/services/books/book_submissions test/lib/services/lists`. Expected: PASS.

- [ ] **Step 5: Commit**: `Import author list check: the finder asks before it answers "new"`

---

### Task 4: Score it before it ships

**Files:**
- Create: `app/lib/services/books/author_duplicates/evaluate_incoming.rb`
- Modify: `lib/tasks/books/author_duplicates.rake` (`evaluate_incoming`; the 35 pairs move to one place both tasks read), `docs/data-quality/author-duplicate-checks.md`
- Test: `test/lib/services/books/author_duplicates/evaluate_incoming_test.rb`

**Interfaces:**
- Consumes: `SameWorkInListTask`, `BookLine`, `BookList::Entry`, and the case file `docs/data-quality/author-duplicate-cases-2026-12-16.jsonl.gz`.
- Produces `EvaluateIncoming.call(path:, expected_pairs:, task_class: SameWorkInListTask, progress: nil) -> Result`, `data: {known: {asked:, right_high:, right_lower:, wrong_high:, none:}, fresh: {asked:, matched_high:, matched_lower:, none:}, failed:, details:}`.

Two kinds of probe, both from the 45 "sample" authors only:
- **Known:** for each expected pair whose two titles differ after `ExactLookup.key` (an equal title is matched by the finder's own rule and never reaches this step): the duplicate is taken out of the author's list and sent as the incoming book, with its title, subtitle and year and without its alternate titles. Right is the pair's other book.
- **Fresh:** for each author, the three lowest-id books that are in no expected pair: each is taken out and sent as the incoming book. The right answer is none.

- [ ] **Step 1: Write the failing test** with a small case file and a fake task: one known probe answered right at high, one right at medium, one wrong at high, one none; a pair with equal titles is skipped; fresh probes answered none and one at high; one failed call. Assert every count and that `details` holds a row for each wrong or lower answer.

- [ ] **Step 2: Run it** (FAIL), **implement, run it again** (PASS). Commit: `Import author list check: scoring against the saved cases`

- [ ] **Step 3: Run it for real.** `bin/rails books:author_duplicates:evaluate_incoming`: about 165 AI calls, `ai_chats` rows only. Targets: **known: at least 24 right at high, and no more than 1 wrong at high. Fresh: no more than 2 matched at high**, each read by hand, since a hand-missed duplicate will show up here as a match.

- [ ] **Step 4: If a target is missed,** read the misses and change the system message, then run again. At most three rounds. A wrong high match matters more than a missed one: when the two pull against each other, give up right answers. If it still misses, stop and bring the numbers to Shane rather than moving a target.

- [ ] **Step 5: Add a section** "Before a book is created" to `docs/data-quality/author-duplicate-checks.md` with each round's numbers and the wrong answers, and update its manifest summary.

- [ ] **Step 6: Commit**: `Import author list check: scored against known duplicates`

---

### Task 5: Docs

**Files:**
- Modify: `docs/features/import-finder.md`, `docs/manifest.yml`, `docs/launch-todo.md`

- [ ] **Step 1: `import-finder.md`.** Add the step to "The four stages" (it sits between the AI and Record, books only): when it runs, what high, medium, low and a failure do, that a `verify` run skips it, and that a created book makes its author due for the author check, which is what raises the pair. Add `ai_calls` to the contract table. Replace the line in "Author duplicate checks" that says this is not built yet. Update the manifest summary.

- [ ] **Step 2: `launch-todo.md`.** Nothing is run by hand. Add a deploy note after the last step in use: from this deploy an import may match a book to an existing translation; a wrong one shows as a matched, AI-decided, high-confidence match decision whose reason starts `Same work as a book we hold by this author`, and the admin Match Decisions page finds them with decided by "AI" and outcome "matched".

- [ ] **Step 3: Run everything.** `bin/rails test`, `CI=1 bin/rails zeitwerk:check`, `bundle exec standardrb`. Expected: all pass with no new warnings.

- [ ] **Step 4: Commit**: `Import author list check: docs`

## After the last task

Whole-branch review, then ask Shane before pushing or opening the pull request. Merging deploys, and this one is live at once: there is no switch, because the step only replaces "create a new book" with "use the one we have" when the AI is sure.
