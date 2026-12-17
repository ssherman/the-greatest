# Author Duplicate Checks Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An AI compares each books author's whole list, highest-ranked author first, and puts every suspected duplicate book and author into the existing duplicate queue, then keeps doing so as lists change.

**Architecture:** New services in `app/lib/services/books/author_duplicates/`. One table remembers what each author's last check saw; one SQL query compares that with the live tables to say who is due. A scheduled job feeds due authors to a Sidekiq capsule, and each job makes one to three AI calls and raises pairs through `Services::DuplicateCandidates::Flag`.

**Tech Stack:** Rails 8.1, PostgreSQL, Sidekiq 8, OpenAI structured output through `Services::Ai::Tasks::BaseTask`, Minitest 6 + fixtures + Mocha.

**Spec:** `docs/superpowers/specs/2026-12-16-author-duplicate-checks-design.md`. This plan covers sections 1 to 5 (the first pull request). Section 6, the check before an import creates a book, gets its own plan after this merges.

## Global Constraints

- Rails commands run from `web-app/`. Lint: `bundle exec standardrb`. Never run brakeman. Never commit to `main`; do not push or open a PR without Shane's word.
- The dev database is shared and not disposable: migrations only add. `bin/rails db:migrate` runs annotaterb itself; never set `ANNOTATERB_SKIP_ON_DB_TASKS`. Keep only annotation lines for columns in this branch's `schema.rb`.
- Use Rails generators for the model, migration and jobs.
- Nothing here merges or edits a book or an author. Pairs go through `Flag` only.
- The duplicate queue, its tools, its page and its Copy prompt do not change, except for the new source value.
- No limit on how many pairs may wait in the queue.
- AI tasks use the `fast` role. High and medium confidence are raised; low is stored on the check row and never raised.
- A failed AI answer raises no book pairs and leaves the author due.
- Reading an author's list must not query per book (the largest hold over 200).
- Inside `Services::Books`, root-anchor models: `::Books::Book`, `::DuplicateCandidate`.
- Services return `Result = Struct.new(:success?, :data, :errors, keyword_init: true)`.
- Minitest 6: `assert_nil`. Stub every AI call. A clean run prints no new warnings.

## Review Focus

1. **A book credited to both copies of an author** must appear once in the list sent to the AI, or the AI pairs it with itself. Test in Task 3.
2. **A book added while the AI call is running** must leave the author due, not be marked as seen. Test in Task 4.
3. **An author merged or deleted after being queued**: the job does nothing and does not raise. Test in Task 4.
4. **A very common name** (40 "Michael Adams" records): the AI is asked about at most 30, and the author does not stay due forever because of the rest. Test in Task 2 and Task 4.
5. **A book with two authors**, both checked: one pair in the queue, not two. Test in Task 4.

## File Structure

| File (under `web-app/`) | Responsibility |
|---|---|
| `app/models/books/author_duplicate_check.rb` | What one author's last check saw and found |
| `app/lib/services/books/author_duplicates/snapshot.rb` | The "seen" keys of given authors, now |
| `.../due_authors.rb` | Who is due, in order |
| `.../group.rb`, `.../author_line.rb` | Records that may be the same person, and how one is described to the AI |
| `.../book_list.rb`, `.../hints.rb`, `.../goodreads_works.rb` | The books to compare and the evidence beside them |
| `.../compare_books.rb` | The AI comparison, long lists included |
| `.../preference.rb`, `.../raise_pairs.rb` | Which record anchors a group, and the pairs it becomes |
| `.../check_author.rb` | The whole check for one author |
| `.../evaluate.rb`, `.../status.rb` | Scoring against known answers; the numbers for Shane |
| `app/lib/services/ai/tasks/books/latin_name_task.rb`, `group_same_books_task.rb` | The two new AI questions |
| `app/sidekiq/books/author_duplicates/{check_author,scheduler,goodreads_works}_job.rb` | Running it |
| `config/initializers/author_duplicates.rb`, `lib/tasks/books/author_duplicates.rake` | Settings and commands |

## Before Task 1

- [ ] `worktree-duplicates-agent-queue` must be merged to `main`. If it is not, stop and tell Shane. Then `git fetch origin && git merge origin/main`.
- [ ] Copy the five gitignored files from the main checkout: `.env`, `web-app/.env`, `web-app/config/master.key`, `web-app/e2e/.env`, `web-app/node_modules`.
- [ ] `bin/rails test test/lib/services/duplicate_candidates test/lib/services/books` passes before any change.

---

### Task 1: The check row, and who is due

**Files:**
- Create (generator `bin/rails g model Books::AuthorDuplicateCheck`): the migration, `app/models/books/author_duplicate_check.rb`, its test and fixture file (leave the fixture file empty)
- Modify: `app/models/books/author.rb` (association), `app/models/duplicate_candidate.rb` (source), `config/api/v1/admin_openapi.yaml` (the `raised_by` enum, which lists every source)
- Create: `app/lib/services/books/author_duplicates/snapshot.rb`, `due_authors.rb`
- Test: `test/lib/services/books/author_duplicates/snapshot_test.rb`, `due_authors_test.rb`, `test/models/books/author_duplicate_check_test.rb`

**Interfaces:**
- Produces table `books_author_duplicate_checks`: `author_id` bigint not null, unique, FK `on_delete: :cascade`; `latin_key` string; `seen_book_keys` bigint array, default `[]`, not null; `seen_author_ids` bigint array, default `[]`, not null; `books_count` integer default 0 not null; `pairs_raised` integer default 0 not null; `low_confidence` jsonb default `[]` not null; `ai_chat_id` bigint FK `on_delete: :nullify`; `checked_at` datetime, null until a check has finished; `attempted_at` datetime, set while a check is running or has failed, null after it succeeds; `latin_asked_at` datetime, when the Latin spelling was asked for.
- Produces `Books::Author has_one :duplicate_check, class_name: "Books::AuthorDuplicateCheck", dependent: :delete`.
- Produces `DuplicateCandidate.sources["author_check"] == 7`.
- Produces `AuthorDuplicates::Snapshot.call(author_ids) -> {author_id => Seen}` where `Seen = Data.define(:book_keys, :author_ids)`, with an entry for every id asked for (empty arrays when there is nothing).
- Produces `AuthorDuplicates::DueAuthors.ids(limit:) -> [Integer]` and `.count -> Integer`. `DueAuthors::RETRY_AFTER = 6.hours`: `.ids` leaves out an author whose `attempted_at` is more recent than that, so one that keeps failing is not queued, and paid for, every five minutes. `.count` includes them.

- [ ] **Step 1: Generate and write the migration, then migrate**

Run: `bin/rails db:migrate` and `RAILS_ENV=test bin/rails db:migrate`. Expected: only the new table in the `schema.rb` diff; the annotation diff touches only the new model's files.

- [ ] **Step 2: Write the failing tests**

`snapshot_test.rb`:
- `a key per title, subtitle and alternate title of each book`: a book with title, subtitle and two alternates gives 4 `book_keys`; changing only the letter case of the title gives the same keys; changing the title changes exactly one.
- `leaves out provisional books and books being rebuilt`.
- `author_ids are the other records sharing a name key or a stored latin_key, without dismissed pairs`: `Jane Quill` and an author whose alternate name is `Jane Quill` see each other; an author whose check row has `latin_key: "jane quill"` is seen by both; after `DuplicateCandidate.create!(item_type: "Books::Author", ..., status: :not_duplicate)` the dismissed pair no longer see each other.

`due_authors_test.rb`. Helper: `mark_seen(author)` creates the check row from `Snapshot.call([author.id])` with `checked_at: Time.current`.
- `two books and no row is due; one book and no row is not`.
- `two records of one name with one book each are both due`.
- `a name with no Latin letter is due with a single book`.
- `once seen, not due`.
- `a new book, a new title or a new alternate title makes it due, even written past the callbacks`: use `update_columns` and `insert_all`, the way the sync writes.
- `losing a book does not`.
- `a new record sharing the name does`.
- `a provisional book does not; promoting it does`.
- `ranked authors by rank first, then authors with a ranked book, then most books`.
- `limit and count`.
- `an author attempted an hour ago and not finished is counted but not handed out; one attempted 7 hours ago is`.

Run: `bin/rails test test/lib/services/books/author_duplicates`. Expected: FAIL, uninitialized constants.

- [ ] **Step 3: Implement both classes**

The query below was run on production on 2026-12-16 with an empty and a full check table: 3.3 to 3.8 seconds for 24,611 due authors. Keep its shape. An earlier version that joined `held` on `= ANY(ids)` took 21 seconds.

```sql
WITH keys AS (
  SELECT id AS author_id, unnest(name_keys) AS key FROM books_authors
  UNION SELECT author_id, latin_key FROM books_author_duplicate_checks WHERE latin_key IS NOT NULL
), pairs AS MATERIALIZED (
  SELECT DISTINCT x.author_id, y.author_id AS other_id
  FROM keys x JOIN keys y ON y.key = x.key AND y.author_id <> x.author_id
  WHERE NOT EXISTS (SELECT 1 FROM duplicate_candidates d
    WHERE d.item_type = 'Books::Author' AND d.status = :not_duplicate
      AND d.item_a_id = LEAST(x.author_id, y.author_id) AND d.item_b_id = GREATEST(x.author_id, y.author_id))
), sharers AS MATERIALIZED (
  SELECT author_id, array_agg(other_id) AS ids FROM pairs GROUP BY author_id
), held AS MATERIALIZED (
  SELECT ba.author_id, count(DISTINCT b.id) AS books,
    array_agg(DISTINCT ('x' || left(md5(b.id || ':' || lower(f.form)), 16))::bit(64)::bigint) AS book_keys
  FROM books_book_authors ba
  JOIN books_books b ON b.id = ba.book_id AND NOT b.provisional AND b.id NOT IN (<BeingRebuilt.book_ids_relation>)
  CROSS JOIN LATERAL (SELECT b.title AS form UNION ALL SELECT b.subtitle UNION ALL SELECT unnest(b.alternate_titles)) f
  WHERE f.form <> '' GROUP BY ba.author_id
), sharer_books AS (
  SELECT p.author_id, sum(h.books) AS books FROM pairs p JOIN held h ON h.author_id = p.other_id GROUP BY p.author_id
), due AS (
  SELECT h.author_id, h.books FROM held h
  JOIN books_authors a ON a.id = h.author_id
  LEFT JOIN sharers s ON s.author_id = h.author_id
  LEFT JOIN sharer_books sb ON sb.author_id = h.author_id
  LEFT JOIN books_author_duplicate_checks c ON c.author_id = h.author_id
  WHERE CASE WHEN c.author_id IS NULL
    THEN h.books + COALESCE(sb.books, 0) >= 2 OR a.name !~ '[A-Za-z]'
    ELSE NOT (h.book_keys <@ c.seen_book_keys) OR NOT (COALESCE(s.ids, '{}') <@ c.seen_author_ids) END
)
```

Order: author rank under `::Books::Authors::RankingConfiguration.default_primary` (nulls last), has a book ranked under `::Books::RankingConfiguration.default_primary`, `books` descending, `author_id`. Both configurations may be nil.

`Snapshot` must produce identical keys, so the hash expression, the book filter and the pair rule live in one place both use. `Snapshot` filters by the given ids before aggregating: it runs once per check and must not scan the catalogue.

- [ ] **Step 4: Run the tests and the API contract tests**

Run: `bin/rails test test/lib/services/books/author_duplicates test/models test/integration/api/v1/admin_contract_coverage_test.rb test/controllers/api/v1/admin`. Expected: PASS.

- [ ] **Step 5: Commit**: `Author duplicate checks: what was seen, and who is due`

---

### Task 2: Records that may be the same person

**Files:**
- Create: `app/lib/services/ai/tasks/books/latin_name_task.rb`, `app/lib/services/books/author_duplicates/group.rb`, `author_line.rb`
- Modify: `app/lib/services/books/goodreads_replay/find_author_duplicates.rb` (its private `line` moves to `AuthorLine`)
- Test: the matching test files

**Interfaces:**
- Produces `LatinNameTask.new(author_name:, titles:, parent: nil)`; `call` returns a `Services::Ai::Result` with `data: {name: String | nil}`. The schema has `latin_name` (nullable) and `confidence`; low confidence, a blank answer, or an answer with no Latin letter gives nil. An unknown confidence is a failure.
- Produces `AuthorLine.call(author) -> String`, the exact text `FindAuthorDuplicates#line` builds today.
- Produces `Group.call(author:) -> [::Books::Author]`, `author` first, identifiers preloaded, at most `Group::MAX = 30`.

- [ ] **Step 1: Write the failing tests**

`group_test.rb`:
- `records sharing a name or alternate name join, the author first`.
- `a latin key joins in both directions`: once the check row of `Сара Вайнман` holds `latin_key: "sarah weinman"`, calling it for either record returns the other.
- `placeholders, places and dismissed pairs never join` (`Unknown`, `China`; use `AuthorKind.kind(author) != :person`).
- `a common name is capped at 30, keeping the records with the most books`.

`latin_name_task_test.rb`: the fast role; the prompt holds the name and up to 10 titles; each of the nil cases above; an unknown confidence fails. Follow `group_same_authors_task_test.rb`.

`author_line_test.rb`: names, also-known-as, life dates, titles and ids appear. The existing `find_author_duplicates_test.rb` must pass unchanged.

- [ ] **Step 2: Run them.** Expected: FAIL, uninitialized constants.

- [ ] **Step 3: Implement.** The task's system message says: give the spelling the author is usually published under in English-language books; a transliteration only when there is no usual one; null when unsure; never guess a different person.

- [ ] **Step 4: Run** `bin/rails test test/lib/services/books/author_duplicates test/lib/services/ai/tasks/books test/lib/services/books/goodreads_replay`. Expected: PASS.

- [ ] **Step 5: Commit**: `Author duplicate checks: records that may be one person`

---

### Task 3: Comparing the books

**Files:**
- Create: `book_list.rb`, `hints.rb`, `goodreads_works.rb`, `compare_books.rb` in `app/lib/services/books/author_duplicates/`; `app/lib/services/ai/tasks/books/group_same_books_task.rb`
- Test: the matching test files

**Interfaces:**
- Produces `BookList::Entry = Data.define(:id, :title, :subtitle, :alternate_titles, :year, :collection, :ranked)`.
- Produces `BookList.call(author_ids) -> [Entry]`: catalog books only, none being rebuilt (`Services::DuplicateCandidates::BeingRebuilt.book_ids`), each once, ranked first by rank, then by title.
- Produces `Hints = Data.define(:title, :isbn, :goodreads_work)`, each an array of id arrays (two ids or more). `Hints.for(entries) -> Hints` reads the database for the last two; `Hints.titles(entries) -> [[id, ...]]` is pure; `hints.between(id_a, id_b) -> ["title", "isbn", "goodreads_work"]` (those that hold both).
- Produces `GoodreadsWorks.by_work(book_ids) -> {best_book_id => [book_id, ...]}`.
- Produces `GroupSameBooksTask.new(author_names:, book_lines:, hint_lines:, focus: nil, parent: nil)`, `focus` a Range of line numbers; result `data: {groups: [{members: [Integer], confidence: String, reason: String}]}`.
- Produces `CompareBooks.call(author_names:, entries:, hints:, parent: nil, task_class: GroupSameBooksTask) -> Result`, `data: {groups: [{ids:, confidence:, reason:}], low: [{ids:, reason:}], ai_chat:}`; `CompareBooks::PART = 100`.

- [ ] **Step 1: Write the failing tests**

`book_list_test.rb`: the filters and the order above; `a book credited to both given authors appears once`; `the query count does not grow with the number of books` (compare 2 books with 12, using the query-count assertion the suite already has, or `ActiveSupport::Notifications`).

`hints_test.rb`:
- Titles agree on any of title, `title: subtitle` (`TitleForms.full`) or an alternate title, compared with `ExactLookup.key`.
- `volumes do not count as a shared title`: `Saga` / `Vol. 2` and `Saga` / `Vol. 3` share a title but not their digits, so there is no hint. Two books give a title hint only when the digits in `title subtitle` are the same.
- A shared value across `books_work_isbn13`, `books_work_ean13`, `books_work_isbn10` or `books_work_asin` is an ISBN hint.

`goodreads_works_test.rb`: two books whose Goodreads ids have pages with the same `best_book_id` are one work; so are a book whose page points at 46132 and a book that itself holds Goodreads id 46132 with no page; a page without a `best_book_id` gives nothing.

`group_same_books_task_test.rb`: numbered lines and hint lines in the prompt; with `focus: 101..200` the prompt says to report only groups holding at least one of books 101 to 200; members out of range, repeated or alone are dropped; a book named in two groups stays in the first; an unknown confidence fails.

`compare_books_test.rb`, with a fake task class as in `find_author_duplicates_test.rb`:
- One call for 100 entries with no focus. 250 entries make 3 calls, each holding all 250 lines, with focus 1..100, 101..200 and 201..250.
- Numbers map back to the right ids.
- Groups from different calls that overlap become one, at the lower confidence of the two, with the first reason.
- Low groups go to `low` and are not merged into the others.
- One failed call fails the whole comparison.

- [ ] **Step 2: Run them.** Expected: FAIL, uninitialized constants.

- [ ] **Step 3: Implement.** A book line reads `12. To the Lighthouse: A Novel | also: Al faro; Vers le phare | 1927 | collection | ranked`, leaving out what is missing and showing at most 10 alternate titles. A hint line reads `Same Goodreads work: 3, 14`. The system message, verbatim (Task 5 may tune it):

```text
You are finding duplicate records in a book catalogue. You are given the numbered list of every book we hold by one author. Group the records that are the same work.
The list mixes languages. Translate each title and use what you know of this author's works: a translation and its original are the same work, even when the translated title is nothing like the original.
Same work:
- a translation, a retitled edition, another spelling or transliteration;
- the same title with and without a descriptive subtitle;
- a collection the author fixed (Dubliners, Ficciones) and its translation.
Not the same work:
- a collection, omnibus or box set and a work inside it;
- one volume, part or issue and another, or the whole; check the volume numbers;
- different selections ("Selected Stories", "Best Of") whose contents are not known to match;
- an adaptation, graphic novel, study guide, summary or abridgement and its source;
- a book and its sequel.
Years and subtitles in this catalogue are sometimes wrong, so a different year alone does not make a different work, and the same year alone proves nothing.
The hints are evidence, not proof: an ISBN is sometimes on the wrong book, and an alternate title is sometimes another book's.
Leave a book out of every group when it has no duplicate. Most have none.
Give each group a confidence: "high" when you know it is the same work, "medium" when it is likely, "low" when you are guessing. Give a one-sentence reason naming the original title.
```

- [ ] **Step 4: Run** `bin/rails test test/lib/services/books/author_duplicates test/lib/services/ai/tasks/books`. Expected: PASS.

- [ ] **Step 5: Commit**: `Author duplicate checks: compare an author's whole list`

---

### Task 4: The whole check, and its job

**Files:**
- Create: `preference.rb`, `raise_pairs.rb`, `check_author.rb` in `app/lib/services/books/author_duplicates/`
- Create (generator `bin/rails g sidekiq:job books/author_duplicates/check_author`): `app/sidekiq/books/author_duplicates/check_author_job.rb`
- Test: the matching test files

**Interfaces:**
- Consumes: everything Tasks 1 to 3 produce, and `GroupSameAuthorsTask.new(author_lines:, parent:)`, whose groups are `{members:, confidence:}` with 1-based numbers.
- Produces `Preference.books(ids) -> [id]` (rank, then most lists whose `auto_generated_kind` is nil, then lowest id) and `Preference.authors(ids) -> [id]` (rank, then most books, then lowest id).
- Produces `RaisePairs.call(item_type:, groups:, hints: nil) -> Integer`, the number of pairs new to the queue. `groups` are `{ids:, confidence:, reason:}`.
- Produces `CheckAuthor.call(author:) -> Result`, `data: {outcome: :not_a_person | :nothing_to_compare | :compared, pairs_raised:}`; keyword arguments `latin_task:`, `authors_task:`, `books_task:` default to the real task classes.
- Produces `Books::AuthorDuplicates::CheckAuthorJob.perform_async(author_id, queued_at)`, `queued_at` a Float of epoch seconds; queue `author_duplicates`, `retry: 5`.

- [ ] **Step 1: Write the failing tests**

`raise_pairs_test.rb`:
- `a group of three becomes two pairs with the preferred record`, source `author_check`, evidence `{"reason", "confidence", "decided_by" => "ai", "hints" => [...]}`.
- `a dismissed pair with the anchor pairs the book with the next member instead`: for preference order A, B, C with A-C dismissed, the pairs are A-B and B-C.
- `when every pair is dismissed nothing is raised`, and the dismissed rows are unchanged.
- `raising again returns 0 and adds no row`.
- `a record deleted since the list was read is left out`: agents merge books while the sweep runs, so a group of three with its preferred member gone becomes one pair of the other two, and a group left with one record raises nothing.

Rule: walk the group in preference order; each member after the first is paired with the first earlier member it has no `not_duplicate` row with, or with nobody.

`check_author_test.rb`, with fake tasks:
- `raises the pairs and records what it saw`: the row's `seen_book_keys` and `seen_author_ids` equal `Snapshot`'s, `checked_at` is set, `books_count`, `pairs_raised`, `low_confidence` and the chat are stored, and the author is no longer in `DueAuthors.ids(limit: 1000)`.
- `a placeholder author makes no AI call and stops being due`. The same for a lone author record with fewer than two books.
- `two records the AI calls one person`: an author pair is raised, both records' books go to the books task, and both rows are marked seen.
- `medium counts as the same person; low does not`: with low, no author pair and only this author's books.
- `another confirmed record stays due when it shares a name with someone this check did not ask about`.
- `a name in another alphabet is asked for once`: `latin_key` is saved as `PersonNameKey.call(answer)`, `latin_asked_at` is set, and a second check does not ask again, even when the first answer was nil. When the Latin call itself fails, `latin_asked_at` stays nil.
- `a common name over the cap does not stay due`: 40 sharers, all in `seen_author_ids`.
- `a failed AI call raises no book pairs and leaves the author due`, once for each of the three tasks: `attempted_at` is set, `checked_at` is not, and `DueAuthors.count` still includes the author.
- `a check that succeeds clears attempted_at`.
- `a book added during the AI call leaves the author due`: the fake books task creates the book inside `call`.
- `a book shared by two authors gives one pair after both are checked`.

`check_author_job_test.rb`:
- `does nothing for an author that is gone`.
- `skips when the author was checked after the job was queued` (row `checked_at` later than `queued_at`).
- `raises when the check fails, so Sidekiq retries`: the error is `CheckAuthorJob::CheckFailed` with the result's message.

- [ ] **Step 2: Run them.** Expected: FAIL, uninitialized constants.

- [ ] **Step 3: Implement.** Order inside `CheckAuthor`, which the tests depend on:
  1. Set `attempted_at` (creating the row if needed). Not a person (`AuthorKind.kind`): save the row as checked, stop.
  2. Name has no Latin letter and `latin_asked_at` is nil: ask, then save `latin_key` (or nil) and `latin_asked_at`. The snapshot in the next step needs the key in place.
  3. Build the `Group`, then take the `Snapshot` of every record in it. **Before** any list is read: what arrives later must count as unseen.
  4. More than one record: ask `GroupSameAuthorsTask`, raise author pairs for high and medium groups, and keep the members of the group holding this author.
  5. `BookList`, `Hints`, `CompareBooks`, then `RaisePairs`.
  6. Save this author's row from the snapshot. Save another confirmed member's row only when its snapshot `author_ids` are all in the group asked about, and its name has a Latin letter or its `latin_asked_at` is set. Saving as checked sets `checked_at` and clears `attempted_at`.

  A group of one with fewer than two books stops after step 3. A group of several records is asked about even when they share a single book: the author pair is worth raising by itself.

- [ ] **Step 4: Run** `bin/rails test test/lib/services/books/author_duplicates test/sidekiq/books/author_duplicates`. Expected: PASS.

- [ ] **Step 5: Commit**: `Author duplicate checks: check one author and raise the pairs`

---

### Task 5: Score it against known answers

**Files:**
- Create: `app/lib/services/books/author_duplicates/evaluate.rb`, `lib/tasks/books/author_duplicates.rake`
- Create: `docs/data-quality/author-duplicate-checks.md` and its entry in `docs/manifest.yml`
- Test: `test/lib/services/books/author_duplicates/evaluate_test.rb`

**Interfaces:**
- Consumes: `CompareBooks`, `Hints.titles`, `BookList::Entry`.
- Produces `Evaluate.call(path:, expected_pairs:, task_class: GroupSameBooksTask) -> Result`, `data: {expected:, found:, missed: [[id, id]], extra: [[id, id]], dismissed:, dismissed_grouped: [[id, id]], failed: [author names]}`. High and medium groups count. A pair counts as found when one group holds both ids.
- Produces rake `books:author_duplicates:evaluate`, which reads `docs/data-quality/author-duplicate-cases-2026-12-16.jsonl.gz` and the 35 pairs, kept as a constant in the rake file.

- [ ] **Step 1: Write the failing test.** A two-author file in a tempdir and a fake task: one expected pair found, one missed, one extra, one dismissed pair grouped, one author whose call fails. Assert every key above. Hints come from titles only, since the ids may not exist in this database.

- [ ] **Step 2: Run it** (FAIL), **implement, run it again** (PASS).

- [ ] **Step 3: Run it for real.** `bin/rails books:author_duplicates:evaluate`. It makes about 105 AI calls and writes only `ai_chats` rows to the dev database. Targets: **at least 30 of 35 found, fewer than 9 of 85 dismissed pairs grouped.**

- [ ] **Step 4: If a target is missed,** read the misses and change the system message, then run again. At most three rounds; if it still misses, stop and bring the numbers and the misses to Shane rather than lowering the target. Put no title from the case file in the prompt.

- [ ] **Step 5: Write down the result** in `docs/data-quality/author-duplicate-checks.md`: how the cases were made, the numbers for each round, the misses, and which extra pairs look like real duplicates.

- [ ] **Step 6: Commit**: `Author duplicate checks: scored against known duplicates`

---

### Task 6: Run it over the whole catalogue

**Files:**
- Create: `config/initializers/author_duplicates.rb`, `app/lib/services/books/author_duplicates/status.rb`
- Create (generator): `app/sidekiq/books/author_duplicates/scheduler_job.rb`, `goodreads_works_job.rb`
- Modify: `goodreads_works.rb`, `lib/tasks/books/author_duplicates.rake`, `config/initializers/sidekiq.rb`, `config/schedule.yml`, `config/database.yml`, `test/config/database_config_test.rb`, `test/config/sidekiq_config_test.rb`
- Test: the matching test files, and `test/lib/tasks/books_author_duplicates_rake_test.rb`

**Interfaces:**
- Produces settings on `config.x.author_duplicates`: `enabled` (`BOOKS_AUTHOR_DUPLICATE_CHECKS_ENABLED` is `1` or `true`), `low_water` 100, `batch_size` 300.
- Produces a Sidekiq capsule `author_duplicates`, concurrency 4, queue `author_duplicates`.
- Produces `GoodreadsWorks.pairs_without_shared_author -> [[id, id]]`.
- Produces `Status.call -> String`.
- Produces rake `books:author_duplicates:check[<count>|<author slug>]` and `books:author_duplicates:status`.

- [ ] **Step 1: Write the failing tests**

- `scheduler_job_test.rb`, as in `bookshop_check_scheduler_job_test.rb`: nothing when off; nothing at or above low water; otherwise one `CheckAuthorJob` per due id, in order, with a `queued_at`. `it does not look at how many pairs are waiting`: with 600 pending pairs it still enqueues.
- `goodreads_works_test.rb` additions: two books of one Goodreads work with no author in common are a pair; with one in common they are not; a pair `DerivativeWork.differ?` calls different is left out; provisional and being-rebuilt books are left out.
- `goodreads_works_job_test.rb`: raises those pairs with source `author_check` and reason `Both are editions of one Goodreads work, under different authors.`; nothing when off; a second run adds nothing.
- `books_author_duplicates_rake_test.rb`: a count enqueues that many due authors; a slug enqueues that author whether due or not; anything else aborts with usage and enqueues nothing. Both work while the setting is off, because the first 100 run before the schedule is turned on.
- `status_test.rb`: authors checked and due; pairs from this source waiting, merged and dismissed, for books and authors apart; the dismissed share of the resolved ones, and no division by zero when none are.
- Capsule test: `[4, %w[author_duplicates]]`. Pool test: with `SIDEKIQ_CONCURRENCY=25` the pool is 36.

- [ ] **Step 2: Run them.** Expected: FAIL.

- [ ] **Step 3: Implement.**
  - `database.yml`: the capsule margin goes from `+ 5` to `+ 11`: seven single-thread capsules plus these four. Rename the pool test, which says "single-lane".
  - `schedule.yml`: `books_author_duplicates_scheduler` at `*/5 * * * *`; the due query costs about 3.5 seconds, so not every minute. `books_author_duplicates_goodreads_works` at `40 6 * * *`. Both descriptions say they do nothing unless the variable is set.
  - The rake count form takes ids from `DueAuthors.ids(limit:)`.

- [ ] **Step 4: Run** `bin/rails test test/sidekiq/books test/config test/lib/tasks/books_author_duplicates_rake_test.rb test/lib/services/books/author_duplicates`. Expected: PASS.

- [ ] **Step 5: Commit**: `Author duplicate checks: the sweep, its commands and its status`

---

### Task 7: Retire the old sweep, and the docs

**Files:**
- Delete: `app/lib/services/books/find_duplicates.rb`, `app/sidekiq/books/find_duplicates_job.rb`, `lib/tasks/books/duplicates.rake` and their three tests
- Modify: `test/fixtures/match_decisions.yml:72` (the comment names the deleted service; the row stays)
- Modify: `docs/features/import-finder.md`, `docs/features/open-library-data-service.md:989`, `docs/manifest.yml`, `docs/launch-todo.md`

- [ ] **Step 1: Delete the old sweep.** `grep -rnE "Books::FindDuplicates|FindDuplicatesJob|books:find_duplicates" web-app docs --include="*.rb" --include="*.rake" --include="*.yml" --include="*.md"` must then find only `docs/superpowers/` and `docs/specs/`. Music's own `find_duplicates` stays.

- [ ] **Step 2: Replace "The duplicate sweep" in `import-finder.md`** with "Author duplicate checks": what a check does, when an author is due, what is raised, the settings and commands, and that old `verify: true` sweep decisions are history. Keep the advice there about normalizing stored names. Update the manifest summary.

- [ ] **Step 3: Fix `launch-todo.md`.** The section 6 line becomes: the old sweep covered only the top 100 books and is replaced (say so without naming the deleted command, or the grep in step 1 fails). Add to section 4, after the last step number in use, the rollout, each step marked for Shane to run with `!`:
  1. `books:author_duplicates:check[100]`, then `check[virginia-woolf]`.
  2. Read the pairs raised. If more than a quarter look wrong, stop and fix the prompt.
  3. Set `BOOKS_AUTHOR_DUPLICATE_CHECKS_ENABLED=1` and let it run through every author.
  4. `books:author_duplicates:status` for the total.
  5. The duplicates Copy prompt, whenever wanted, during the sweep or after.

- [ ] **Step 4: Run everything.** `bin/rails test`, `CI=1 bin/rails zeitwerk:check`, `bundle exec standardrb`. Expected: all pass with no new warnings.

- [ ] **Step 5: Commit**: `Retire the old duplicate sweep; docs and rollout steps`

## After the last task

Whole-branch review, then ask Shane before pushing or opening the pull request. Merging deploys, but nothing runs until he sets the variable or runs the rake task.
