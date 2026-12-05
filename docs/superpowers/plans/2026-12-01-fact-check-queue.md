# Fact-Check Queue Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A `books.fact_check` agent queue that checks the year, original language, title and subtitle of
books from submissions and of books whose stored year or language a confident answer contradicted, and
that may overwrite a wrong value, with every change listed and revertible on the admin page.

**Architecture:** A new queue type on the existing engine (`Services::EnrichmentQueue`), filled hourly by
the existing `EnrichmentQueue::FillJob`. Its applier (`Services::Books::FactCheck::RecordAnswer`) is the only
code that overwrites book facts, and it never touches a field a person set or cleared. A new
`human_set_fields` table records admin edits. Two source fixes come with it: a subtitle guard and a one-off
repair of duplicated subtitles, and a list-audit prompt change for credits.

**Tech Stack:** Rails 8, Postgres (jsonb), Sidekiq + sidekiq-cron (`config/schedule.yml`), OpenAI::BaseModel
schemas validated with JSONSchemer, ViewComponents/ERB + daisyUI 5, Minitest + Mocha, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-01-fact-check-queue-design.md` (approved by Shane 2026-12-01).
Read it before starting any task.

## Global Constraints

- Run Rails and yarn commands from `web-app/`. Docs live in `docs/` at the repository root.
- Generators for every model, controller and job: `bin/rails generate model ...`, `bin/rails generate controller ...`,
  `bin/rails generate sidekiq:job ...` (never `generate job`).
- Migrations are additive only. `bin/rails db:migrate` runs annotaterb; commit its annotation changes with the
  migration. Never set `ANNOTATERB_SKIP_ON_DB_TASKS`. The dev database is shared between worktrees: delete only
  annotation lines for columns this branch's `schema.rb` does not have.
- Rails 8 enum syntax: `enum :set_via, {admin_ui: 0, api: 1}`.
- Services return `Result = Struct.new(:success?, :data, :errors, keyword_init: true)`.
- Minitest 6: `assert_nil`, never `assert_equal nil, x`. Controller tests assert behaviour (status, redirects,
  records), never HTML or copy.
- `bundle exec standardrb` must be clean (not `bin/rubocop`). No brakeman.
- The queue engine is unchanged: `Fill`, `Claim`, `Submit`, `Skip`, `Apply` and the five admin MCP tools.
  Rows the fill inserts keep reason `missing`; `EnrichmentRequest::REASONS` is unchanged.
- Every other queue type stays blanks-only. Only `books.fact_check` overwrites.
- Titles are never cut or split. A title correction may change only capitalisation, punctuation and spacing.
  Slugs are kept. The old title is never added to `alternate_titles`.
- Fact-check writes never go through `Services::Books::AdminUpdate` (that would record them as a person's
  edit). Reverts do go through it (a revert is a person's decision).
- Ledger rows: kind `books.fact_check`, mode `agent`, provider `"agent"`, model nil, citations = the request's
  sources; non-fact keys from `Services::Books::QueueTypes::LedgerEntries.for_request(request, context: "agent")`.
- Long work runs in Sidekiq: the subtitle repair's write path is a job, never inline in a rake task.
- daisyUI 5 only: none of `form-control`, `label-text`, `input-bordered`, `select-bordered`, `table-hover`, `tabs-boxed`.
- Never commit to `main`. Work on branch `worktree-fact-check-queue`. Do not push or open a PR unless Shane asks.

## Review Focus

1. **Non-Latin titles.** `Titles::Compare.normalize` must keep letters of every script: "曙光の章" and
   "Smrt krásných srnců" must not normalise to an empty string, and two different CJK titles must not compare
   equal. Test in Task 3.
2. **Accents are words, not punctuation.** A correction that only adds or removes diacritics ("Na vlnach TSF"
   → "Na vlnách TSF") is refused as `different_title`, as the spec limits fixes to case, punctuation and
   spacing. Test in Task 3 (Compare) and Task 5 (RecordAnswer).
3. **A subtitle correction the title already contains** is refused (`in_title`), so the check cannot recreate
   the duplicate it exists to remove. Test in Task 5.
4. **Out-of-range year** (`2999`, or later than next year) is `invalid` and not written; a negative year (an
   ancient work) is valid. Test in Task 5.
5. **Language answers that are not a new value:** a name not in `languages` is `no_match`; the stored language
   in other case ("czech") is `unchanged`, not a write. Test in Task 5.

---

### Task 1: Record what a person set (`human_set_fields`)

**Files:**
- Create (generator): `web-app/db/migrate/<ts>_create_human_set_fields.rb`, `web-app/app/models/human_set_field.rb`,
  `web-app/test/models/human_set_field_test.rb`, `web-app/test/fixtures/human_set_fields.yml`
- Modify: `web-app/app/models/books/book.rb` (association), `web-app/app/lib/services/books/admin_update.rb`,
  `web-app/app/lib/books/book/merger.rb` (`reconcile_scalars`)
- Test: `web-app/test/lib/services/books/admin_update_test.rb`, `web-app/test/lib/books/book/merger_test.rb`

**Interfaces:**
- Produces: `HumanSetField` (table `human_set_fields`: `settable_type`, `settable_id`, `field_name`, `set_by_id`
  → users, nullable, `set_via` integer not null, timestamps; unique index on
  `(settable_type, settable_id, field_name)`); `HumanSetField::SETTABLE = {"Books::Book" => %w[title subtitle first_published_year original_language_id]}`;
  `enum :set_via, {admin_ui: 0, api: 1}`; `HumanSetField.carry_over(source:, target:) -> Integer`;
  `Books::Book#human_set_fields` (`has_many ..., as: :settable, dependent: :delete_all`).

- [ ] **Step 0: Worktree setup.** The worktree lacks the five gitignored files. Copy `.env`, `web-app/.env`,
  `web-app/config/master.key`, `web-app/e2e/.env` from the main checkout
  (`git worktree list --porcelain | head -1 | cut -d' ' -f2`) and symlink `web-app/node_modules` to the main
  checkout's. Then `bin/rails db:test:prepare`. Expected: `bin/rails test test/models/cleared_field_test.rb` passes.

- [ ] **Step 1: Generate the model.** `bin/rails generate model HumanSetField settable:references{polymorphic} field_name:string set_by:references set_via:integer`.
  Edit the migration: `field_name` and `set_via` `null: false`; `set_by` → `foreign_key: {to_table: :users}, null: true`;
  add the unique index above. Replace the generated fixtures file's placeholder rows with nothing (a comment
  line), since a polymorphic placeholder fixture will not load. Run `bin/rails db:migrate` and keep the
  annotation changes.

- [ ] **Step 2: Write the failing tests.**

`test/models/human_set_field_test.rb`:
```ruby
test "carry_over moves a row when the survivor holds the same value" do
  source = Books::Book.create!(title: "Krakatit", first_published_year: 1924)
  target = Books::Book.create!(title: "Krakatit", first_published_year: 1924)
  source.human_set_fields.create!(field_name: "first_published_year", set_via: :admin_ui)
  assert_equal 1, HumanSetField.carry_over(source: source, target: target)
  assert_equal ["first_published_year"], target.human_set_fields.pluck(:field_name)
end

test "carry_over leaves a row behind when the survivor's value differs or it has its own row" do
  # differing year -> 0 moved; target with its own row for the field -> 0 moved
end
```

`test/lib/services/books/admin_update_test.rb` (add):
```ruby
test "a changed non-blank book field is recorded as set by a person" do
  result = Services::Books::AdminUpdate.call(book: book, attrs: {first_published_year: 1967}, user: users(:admin_user), via: :api)
  assert result.success?
  row = book.human_set_fields.find_by!(field_name: "first_published_year")
  assert_equal [users(:admin_user).id, "api"], [row.set_by_id, row.set_via]
end

test "saving an unchanged field records nothing" do
  # attrs carry the book's current year -> no human_set_fields row
end

test "clearing a field removes its set row and records the clear" do
  # set row exists; attrs {first_published_year: nil} -> set row gone, cleared_fields row present
end

test "authors record no set rows" do
  # Services::Books::Authors::AdminUpdate (shares persist) on birth_year -> HumanSetField.count unchanged
end
```

`test/lib/books/book/merger_test.rb` (add): a merge whose source has a set row for `subtitle` and whose
survivor ends with the same subtitle carries the row (`target.human_set_fields` names `subtitle`).

- [ ] **Step 3: Run them.** `bin/rails test test/models/human_set_field_test.rb test/lib/services/books/admin_update_test.rb test/lib/books/book/merger_test.rb`. Expected: the new tests FAIL.

- [ ] **Step 4: Implement.**
  - `HumanSetField.carry_over(source:, target:)`: for each source row, skip when target has a row for that
    field or `target.public_send(field) != source.public_send(field)`; else `update!(settable: target)`.
    Returns the count moved. Same shape as `ClearedField.carry_over`.
  - `Services::Books::AdminUpdate.persist`: after the clearable loop, for each field in
    `HumanSetField::SETTABLE.fetch(record.class.name, []) & attrs.keys` whose value changed: present now →
    find-or-initialize the row, set `set_by` and `set_via: via`, save; blank now → delete the row.
  - Merger: add `merge_human_set_fields` (`@stats[:human_set_fields] = ::HumanSetField.carry_over(...)`) as the
    last call in `reconcile_scalars`, after `merge_cleared_fields`, so it compares final values.

- [ ] **Step 5: Run the tests.** Same command. Expected: PASS. Then `bin/rails test test/lib/books test/lib/services/books/admin_update_test.rb test/controllers/api/v1/admin/books` — PASS.

- [ ] **Step 6: Commit.** `git add -A web-app && git commit -m "Record book fields an admin set (human_set_fields)"`

---

### Task 2: Protection

**Files:**
- Create: `web-app/app/lib/services/books/fact_check.rb`, `web-app/app/lib/services/books/fact_check/protection.rb`
- Test: `web-app/test/lib/services/books/fact_check/protection_test.rb`

**Interfaces:**
- Consumes: `Books::Book#human_set_fields` (Task 1), `#cleared_fields`, `CorrectionField` (status `applied`).
- Produces: `Services::Books::FactCheck::FIELDS = {"first_published_year" => "first_published_year", "original_language" => "original_language_id", "title" => "title", "subtitle" => "subtitle"}`
  (answer key → column); `Services::Books::FactCheck::Protection.for(book) -> Set<String>` of protected
  **column** names.

- [ ] **Step 1: Write the failing tests.**
```ruby
test "a cleared, a set and a corrected field are protected; others are not" do
  book.cleared_fields.create!(field_name: "subtitle", cleared_via: :admin_ui)
  book.human_set_fields.create!(field_name: "original_language_id", set_via: :api)
  correction = Correction.create!(correctable: book, ...) # check corrections.yml for required columns
  correction.correction_fields.create!(field_name: "first_published_year", new_value: 1924, status: :applied)
  assert_equal Set["subtitle", "original_language_id", "first_published_year"], Services::Books::FactCheck::Protection.for(book)
end

test "a pending or rejected correction protects nothing" do
  # status :pending and :rejected -> empty set
end
```
- [ ] **Step 2: Run.** `bin/rails test test/lib/services/books/fact_check/protection_test.rb`. Expected: FAIL (uninitialized constant).
- [ ] **Step 3: Implement** `Protection.for(book)`: union of the book's `cleared_fields` names, `human_set_fields`
  names and applied `correction_fields` names (any value, blank or not) for `correctable: book`, intersected
  with `FIELDS.values`. `fact_check.rb` is a module holding only `FIELDS`.
- [ ] **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit.** `git commit -m "Fact check: which fields a person protected"`

---

### Task 3: Title comparison and the subtitle guard

**Files:**
- Create: `web-app/app/lib/services/books/titles/compare.rb`
- Modify: `web-app/app/lib/services/books/apply_book_facts.rb` (`apply_subtitle`),
  `web-app/app/lib/data_importers/books/book/providers/open_library.rb` (`apply_fills`)
- Test: `web-app/test/lib/services/books/titles/compare_test.rb`, `web-app/test/lib/services/books/apply_book_facts_test.rb`,
  the Open Library provider test (find it with `ls test/lib/data_importers/books/book/providers/`)

**Interfaces:**
- Produces: `Services::Books::Titles::Compare.normalize(text) -> String`, `.same?(a, b) -> Boolean`,
  `.subtitle_in_title?(title, subtitle) -> Boolean`.

- [ ] **Step 1: Write the failing tests.**
```ruby
# compare_test.rb
test "case, punctuation and spacing do not make a different title" do
  assert Compare.same?("Confucian china and its modern fate, vol. 1", "Confucian China and Its Modern Fate, Vol. 1")
  assert Compare.same?("Whatever it takes", "Whatever  It Takes!")
end

test "different words or accents make a different title" do
  refute Compare.same?("Transit Maps of the World", "Metro Maps of the World")
  refute Compare.same?("Na vlnach TSF", "Na vlnách TSF")
end

test "non-Latin titles keep their letters" do
  assert_equal "曙光の章", Compare.normalize("曙光の章 ")
  refute Compare.same?("曙光の章", "昭和史")
  assert_equal "smrt krásných srnců", Compare.normalize("Smrt krásných srnců.")
end

test "subtitle_in_title? is true only when the title ends with the subtitle as whole words" do
  assert Compare.subtitle_in_title?("Whatever It Takes: Geoffrey Canada's Quest to Change Harlem and America",
    "Geoffrey Canada's Quest to Change Harlem and America")
  refute Compare.subtitle_in_title?("Surprised by Sin", "The Reader in Paradise Lost")
  refute Compare.subtitle_in_title?("Krakatit", "Krakatit")       # equal is not "in" the title
  refute Compare.subtitle_in_title?("Underworld", "World")         # not a whole word
  refute Compare.subtitle_in_title?("Dune", nil)
end
```
`apply_book_facts_test.rb` (add): a book titled "Whatever It Takes: Geoffrey Canada's Quest to Change Harlem and America"
with no subtitle, answer subtitle `{value: "Geoffrey Canada's Quest to Change Harlem and America", confidence: "high"}`
→ `book.reload.subtitle` is nil and the ledger entry reason is `"in_title"`.
Open Library provider test (add): a fill entry for `subtitle` that the title already ends with is not written.

- [ ] **Step 2: Run.** `bin/rails test test/lib/services/books/titles/compare_test.rb test/lib/services/books/apply_book_facts_test.rb`. Expected: FAIL.
- [ ] **Step 3: Implement.**
  - `normalize`: `text.to_s.unicode_normalize(:nfc).downcase.gsub(/[\p{P}\p{S}]/, " ").squish`. Letters of every
    script and their diacritics survive. `same?` compares normalised values.
  - `subtitle_in_title?`: both normalised; false when the subtitle is blank or equals the title; true when the
    normalised title ends with `" " + normalised subtitle`.
  - `ApplyBookFacts#apply_subtitle`: when the answer's value is present and `Compare.subtitle_in_title?(book.title, value)`,
    `record(:subtitle, fact(:subtitle), applied: false, reason: "in_title")` and return; else `fill_scalar` as now.
  - Open Library `apply_fills`: skip a `subtitle` entry when `Compare.subtitle_in_title?(book.title, entry.theirs)`.
- [ ] **Step 4: Run** the same tests plus `test/lib/data_importers/books/book/providers/`. Expected: PASS.
- [ ] **Step 5: Commit.** `git commit -m "Never fill a subtitle the title already ends with"`

---

### Task 4: Repair the duplicated subtitles

**Files:**
- Create: `web-app/app/lib/services/books/titles/clear_duplicate_subtitles.rb`, `web-app/app/sidekiq/books/clear_duplicate_subtitles_job.rb` (generator: `bin/rails generate sidekiq:job books/clear_duplicate_subtitles`)
- Modify: `web-app/lib/tasks/books/titles.rake`, `docs/launch-todo.md`
- Test: `web-app/test/lib/services/books/titles/clear_duplicate_subtitles_test.rb`, the generated job test,
  `web-app/test/lib/tasks/books_titles_rake_test.rb` (create if absent; follow `books_alternate_titles_rake_test.rb`)

**Interfaces:**
- Consumes: `Compare.subtitle_in_title?` (Task 3), `Protection.for` (Task 2).
- Produces: `Services::Books::Titles::ClearDuplicateSubtitles.call(dry_run:) -> Result` with
  `data: {changes: [{id:, title:, subtitle:}], changed: Integer, skipped_protected: Integer}`;
  `Books::ClearDuplicateSubtitlesJob#perform` (no args; calls it with `dry_run: false`, logs the counts).

- [ ] **Step 1: Write the failing tests.**
```ruby
test "clears a subtitle the title ends with and keeps the title" do
  book = Books::Book.create!(title: "Whatever It Takes: Geoffrey Canada's Quest", subtitle: "Geoffrey Canada's Quest")
  result = ClearDuplicateSubtitles.call(dry_run: false)
  assert_equal [1, "Whatever It Takes: Geoffrey Canada's Quest"], [result.data[:changed], book.reload.title]
  assert_nil book.subtitle
  assert_empty book.cleared_fields   # not a person's clear
end

test "a dry run changes nothing" do ... end
test "a protected subtitle is skipped and counted" do ... end  # human_set_fields row on subtitle
test "a subtitle that is not at the end of the title is left alone" do ... end
```
Rake test: without `APPLY` the task prints `would clear N` and enqueues nothing; with `APPLY=1` it enqueues
one `Books::ClearDuplicateSubtitlesJob` (use `Sidekiq::Testing.fake! { }`) and prints `queued`.

- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.** Pre-filter in SQL (`subtitle IS NOT NULL AND btrim(subtitle) <> '' AND lower(title) LIKE '%' || lower(subtitle)`),
  `find_each`, keep only `Compare.subtitle_in_title?`, skip protected subtitles, `book.update!(subtitle: nil)`
  unless `dry_run` (callbacks reindex search). Rake task `books:titles:clear_duplicate_subtitles`: dry run
  inline, printing up to 50 `id\ttitle\tsubtitle` lines and `would clear N books (M protected, skipped)`;
  `APPLY=1` enqueues the job and prints `queued Books::ClearDuplicateSubtitlesJob`.
- [ ] **Step 4: Add the launch-todo step.** In `docs/launch-todo.md` section 14 (the agent queues), a new step:
  run the task without `APPLY`, read the sample, then run it with `APPLY=1` and watch the worker log for the
  job's count (about 2,390 books on 2026-12-01).
- [ ] **Step 5: Run.** The three test files. Expected: PASS.
- [ ] **Step 6: Commit.** `git commit -m "One-off repair: clear subtitles the title already holds"`

---

### Task 5: Answer schema and the applier

**Files:**
- Create: `web-app/app/lib/services/books/fact_check/answer_schema.rb`, `web-app/app/lib/services/books/fact_check/record_answer.rb`
- Test: `web-app/test/lib/services/books/fact_check/record_answer_test.rb`

**Interfaces:**
- Consumes: `FIELDS`, `Protection.for` (Task 2), `Titles::Compare` (Task 3).
- Produces:
  - `Services::Books::FactCheck::AnswerSchema < OpenAI::BaseModel`: `required :recognized, OpenAI::Boolean`;
    `required :fields, Fields`; `required :note, String, nil?: true`. `Fields` has `first_published_year`
    (`YearCheck`) and `original_language`, `title`, `subtitle` (`TextCheck`). Both checks have
    `required :verdict, String, doc: "confirmed, corrected or unsure"`, `required :confidence, String, doc: "high, medium or low"`
    and `required :sources, OpenAI::ArrayOf[String]`; `YearCheck` has `required :value, Integer, nil?: true` and
    `TextCheck` has `required :value, String, nil?: true`.
  - `Services::Books::FactCheck::RecordAnswer.call(book:, answer:, citations:, extra_facts: {}) -> Enrichment`
    (the ledger row). `answer` has symbol keys at every level.
  - `RecordAnswer::KIND = "books.fact_check"`.
  - Ledger entry per answer key: `{"old", "value", "verdict", "confidence", "sources", "applied", "reason"}`;
    the `original_language` entry also has `"old_id"` and `"value_id"` (names in `old`/`value`).

- [ ] **Step 1: Write the failing tests**, one per row of the spec's write table plus the Review Focus cases.
  A helper builds an answer where every field is `{verdict: "confirmed", value: <stored>, confidence: "high", sources: ["https://example.org/a"]}`
  and each test overrides one field.
```ruby
test "a high correction of a stored year with a source overwrites it and keeps the old value" do
  book = Books::Book.create!(title: "Surprised by Sin", first_published_year: 1971)
  row = record(book, first_published_year: corrected(1967))
  assert_equal [1967, "applied"], [book.reload.first_published_year, row.outcome]
  assert_equal({"old" => 1971, "value" => 1967, "verdict" => "corrected", "confidence" => "high",
    "sources" => ["https://example.org/a"], "applied" => true, "reason" => "corrected"}, row.facts["first_published_year"])
end

test "a medium or low correction of a stored value is held" do ... reason "held", value unchanged end
test "a high correction with no sources is held" do ... end
test "a blank year is filled at medium" do ... reason "filled" end
test "a blank year is not filled at low" do ... reason "held" end
test "a protected field is never written" do ... human_set_fields row; reason "human_set" end
test "confirmed and unsure write nothing" do ... reasons "confirmed", "unsure"; outcome nothing_to_apply end
test "an unknown verdict is invalid" do ... end
test "a capitalisation fix to the title is written; the slug and alternate titles are unchanged" do ... end
test "a title with different words is refused" do ... "Metro Maps of the World" -> reason "different_title" end
test "a title that only adds accents is refused" do ... "Na vlnach TSF" -> "Na vlnách TSF" -> "different_title" end
test "a subtitle corrected to null clears it" do ... duplicated subtitle -> nil, reason "corrected" end
test "a subtitle the title already ends with is refused" do ... reason "in_title" end
test "a year later than next year is invalid; a negative year is written" do ... 2999 -> "invalid"; -750 on blank -> "filled" end
test "a language not in the table is no_match; the same language in other case is unchanged" do ... end
test "a corrected language writes its id and records both names and ids" do ... languages(:russian) -> languages(:french) end
test "recognized false writes nothing and records unrecognized" do ... outcome "unrecognized" end
test "the row carries kind, mode agent, provider agent, citations and extra_facts" do ... end
```
- [ ] **Step 2: Run.** `bin/rails test test/lib/services/books/fact_check/record_answer_test.rb`. Expected: FAIL.
- [ ] **Step 3: Implement `RecordAnswer`.** For each key in `FIELDS`, decide in this order (first match wins):
  `recognized: false` → `unrecognized`; column protected → `human_set`; verdict not one of the three → `invalid`;
  `confirmed`/`unsure` → that word; invalid value (year not an Integer or above `Date.current.year + 1`,
  title blank, `nil` for anything but subtitle) → `invalid`; language name not found case-insensitively in
  `Language` → `no_match`; value equal to stored (language by id) → `unchanged`; title not `Compare.same?` →
  `different_title`; subtitle where `Compare.subtitle_in_title?(title, value)` → `in_title`; stored blank and
  confidence high or medium → write, `filled`; stored present, confidence high, the field's `sources` not empty
  → write, `corrected`; otherwise → `held`. Write all accepted fields and `book.save!` in one transaction, then
  create the ledger row: outcome `applied` when anything was written, else `nothing_to_apply`; `unrecognized`
  for `recognized: false`; `recognized` from the answer; `confidence` nil.
- [ ] **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit.** `git commit -m "Fact check: answer schema and the applier that may overwrite"`

---

### Task 6: The payload

**Files:**
- Create: `web-app/app/lib/services/books/fact_check/payload.rb`
- Test: `web-app/test/lib/services/books/fact_check/payload_test.rb`

**Interfaces:**
- Consumes: `FIELDS`, `Protection.for`, `Services::Books::Categorize::Dossier.build(book:)` (`#record`, `#to_ledger`).
- Produces: `Services::Books::FactCheck::Payload.call(book) -> Hash` with string keys `"book_id"`, `"reason"`
  (`"new_book"` | `"conflict"`), `"record"`, `"fields"`, `"claims"`, `"evidence"`, `"submission"` (nil for a
  conflict); `Payload.submission_for(book) -> Books::BookSubmission | nil` (the newest row naming the book with
  `created_book: true` and `origin_admin?` or `review_approved?`).

- [ ] **Step 1: Write the failing tests.**
```ruby
test "fields carry the stored value, who wrote it and whether a person protected it" do
  # book year 1971; a books.goodreads ledger row with facts first_published_year {value: 1971, applied: true}
  # human_set_fields on title
  fields = Payload.call(book)["fields"]
  assert_equal({"value" => 1971, "written_by" => "books.goodreads knowledge", "protected" => false}, fields["first_published_year"])
  assert_equal true, fields["title"]["protected"]
  assert_equal "unknown", fields["subtitle"]["written_by"]
  assert_equal "Czech", fields["original_language"]["value"]   # the language's name
end

test "claims list every year and language our steps gave, oldest first" do
  # goodreads 1971 applied, book_facts sourced 1967 high already_set
  assert_equal [1971, 1967], Payload.call(book)["claims"]["first_published_year"].map { it["value"] }
end

test "a book from an admin request is new_book and carries the request" do
  # books_book_submissions row: created_book true, origin admin, method title_authors, typed_title, list_id, list_position
  payload = Payload.call(book)
  assert_equal "new_book", payload["reason"]
  assert_equal %w[method typed_title typed_author_names raw_input list_id list_position candidates].sort, payload["submission"].keys.sort
end

test "a request that matched an existing book does not make it new_book" do
  # created_book false -> reason "conflict", submission nil
end
```
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.** `written_by`: the newest `Enrichment` of the book whose `facts -> key ->> 'applied'`
  is `"true"`, as `"#{kind} #{mode}"`; `"unknown"` when none. `claims`: for `first_published_year` and
  `original_language`, every `books.goodreads`, `books.book_facts` and `books.fact_check` row with a non-null
  value for the key, oldest first, at most 10, each `{"step", "mode", "value", "confidence", "applied", "on"}`
  (`on` = the row's date). `evidence`: `dossier.to_ledger.slice("wikidata", "wikipedia", "worldcat", "goodreads")`.
  `submission.candidates`: the match decision's candidates read the way
  `Api::V1::Admin::Books::BookSubmissionResource#decision` reads them, trimmed to
  `{"source", "key", "title", "year", "creators"}`. A reader row carries no list ids (`list_id` and
  `list_position` nil): the reader's own list is private.
- [ ] **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit.** `git commit -m "Fact check: what the agent is shown for each book"`

---

### Task 7: The queue type, registration and the hourly fill

**Files:**
- Create: `web-app/app/lib/services/books/queue_types/fact_check.rb`
- Modify: `web-app/app/lib/services/enrichment_queue/registry.rb` (`TYPE_NAMES`), `web-app/app/lib/services/enrichment_queue/type.rb`
  (`admin_changes?`), `web-app/config/schedule.yml`, `docs/features/enrichment-queue.md`, `docs/features/user-added-books.md`, `docs/launch-todo.md`
- Test: `web-app/test/lib/services/books/queue_types/fact_check_test.rb`, the registry test, the schedule test if one exists

**Interfaces:**
- Consumes: `Payload` (Task 6), `RecordAnswer` + `AnswerSchema` (Task 5), `BookScope`, `LedgerEntries`.
- Produces: `Services::Books::QueueTypes::FactCheck` (`extend BookScope`, which supplies `base_relation`,
  `priority_sql` and `priority_for`) with `kind "books.fact_check"`, `label "Fact check"`,
  `VERSION = 1`, `target_class ::Books::Book`, `candidates(scope:)`, `still_needed?(book)`, `payload(book)`,
  `reference`, `answer_schema`, `prompt_locals` (`{fact_rules: BookFactsTask::FACT_RULES}`), `apply(request)`,
  `admin_changes? = true`. Base `Type.admin_changes? = false`.

- [ ] **Step 1: Write the failing tests** (pattern: `test/lib/services/books/queue_types/book_facts_test.rb`).
```ruby
test "candidates: a book an admin request created" do ... assert_includes candidate_ids, book.id end
test "candidates: a reader book once approved, not while pending" do ... end
test "candidates: not a book a request only matched (created_book false)" do ... end
test "candidates: a book whose latest book_facts row contradicts its year at high confidence" do
  # book year 1971; books.book_facts row facts first_published_year {value: 1967, confidence: "high", reason: "already_set"}
end
test "candidates: not at medium confidence, and not when the latest book_facts row agrees" do ... end
test "candidates: a contradicted original language" do ... end
test "candidates: not a book already fact-checked; yes again when its only fact-check row failed" do ... end
test "candidates: not a book with an open books.book_facts row (pending, claimed, submitted)" do ... end
test "candidates: not a provisional book, nor one with a running enrichment run" do ... end
test "still_needed? is true for a public book even after it was checked, so Re-queue reaches an agent" do ... end
test "apply writes through RecordAnswer and returns the row and outcome" do
  # EnrichmentRequest submitted with an answer correcting the year; Type.apply(request)
  # -> result.data[:outcome] == "applied"; row.facts["queue_request_id"]["value"] == request.id
end
test "the answer schema validates a complete answer and rejects a missing field" do
  # JSONSchemer.schema(Type.answer_schema).valid?(answer) / refute for answer without "subtitle"
end
test "a fill inserts each candidate once with reason missing" do
  Services::EnrichmentQueue::Fill.call(kind: "books.fact_check", scope: "all", limit: nil)
  assert_equal ["missing"], EnrichmentRequest.where(kind: "books.fact_check").distinct.pluck(:reason)
end
```
Registry test: `Registry.fetch("books.fact_check")` returns the class.

- [ ] **Step 2: Run.** `bin/rails test test/lib/services/books/queue_types/fact_check_test.rb`. Expected: FAIL.
- [ ] **Step 3: Implement.** `candidates(scope:)` = `base_relation(scope:)` filtered by these four SQL
  fragments (bind enum values from the models, never literals):
```sql
-- not fact-checked
NOT EXISTS (SELECT 1 FROM enrichments fc WHERE fc.enrichable_type = 'Books::Book'
  AND fc.enrichable_id = books_books.id AND fc.kind = 'books.fact_check' AND fc.outcome <> :failed)
-- no open book-facts research
NOT EXISTS (SELECT 1 FROM enrichment_requests r WHERE r.enrichable_type = 'Books::Book'
  AND r.enrichable_id = books_books.id AND r.kind = 'books.book_facts' AND r.status IN (:pending, :claimed, :submitted))
-- and (submission book OR contradicted)
EXISTS (SELECT 1 FROM books_book_submissions s WHERE s.book_id = books_books.id AND s.created_book
  AND (s.origin = :admin OR s.review_status = :approved))
OR EXISTS (
  SELECT 1 FROM (
    SELECT e.facts FROM enrichments e WHERE e.enrichable_type = 'Books::Book' AND e.enrichable_id = books_books.id
      AND e.kind = 'books.book_facts' AND e.outcome NOT IN (:failed, :skipped)
    ORDER BY e.id DESC LIMIT 1
  ) latest
  WHERE (latest.facts->'first_published_year'->>'reason' = 'already_set'
         AND latest.facts->'first_published_year'->>'confidence' = 'high'
         AND jsonb_typeof(latest.facts->'first_published_year'->'value') = 'number'
         AND (latest.facts->'first_published_year'->>'value')::numeric IS DISTINCT FROM books_books.first_published_year)
     OR (latest.facts->'original_language'->>'reason' = 'already_set'
         AND latest.facts->'original_language'->>'confidence' = 'high'
         AND NOT EXISTS (SELECT 1 FROM languages l WHERE l.id = books_books.original_language_id
                         AND lower(l.name) = lower(btrim(latest.facts->'original_language'->>'value'))))
)
```
  `still_needed?(book)`: `::Books::Book.where(id: book.id, provisional: false).exists?`. `payload` delegates to
  `Payload.call`. `apply(request)`: `RecordAnswer.call(book: request.enrichable, answer: request.answer.deep_symbolize_keys,
  citations: request.sources.uniq, extra_facts: LedgerEntries.for_request(request, context: "agent"))`, wrapped
  in a `Type::Result` with `data: {enrichment: row, outcome: row.outcome}`. Add the class to `TYPE_NAMES`.
- [ ] **Step 4: Schedule the fill.** `config/schedule.yml`:
```yaml
books_fact_check_fill:
  class: EnrichmentQueue::FillJob
  cron: "15 * * * *"
  args: ["books.fact_check", "all", null]
  description: "Queue books for the fact check: books from submissions once their facts are settled, and books whose year or language a confident answer contradicted"
```
- [ ] **Step 5: Run** the new tests, `test/lib/services/enrichment_queue`, `test/lib/services/books/queue_types`,
  and `test/controllers/api/v1/admin/books` (the queue list now has five types; fix any count assertion by
  reading the registry, not by hard-coding 5). Expected: PASS. Then time the candidate query on the dev
  database: `bin/rails runner 'puts Benchmark.realtime { Services::Books::QueueTypes::FactCheck.candidates(scope: "all").count }'`.
  Under 30 seconds keeps the hourly cron; otherwise change the cron to every 6 hours and say so in the doc.
- [ ] **Step 6: Docs.** `docs/features/enrichment-queue.md`: a `### books.fact_check` section under "The four
  types" (rename it "The types") covering the fields, the candidate rule, the wait for book facts, the
  reason in the payload, the write table, protection and `human_set_fields`, the hourly fill, the Changes
  page and Revert (Task 9), and "checked once; Re-queue re-checks". Update "Blanks only is provisional" to say
  fact check is the one type that overwrites. `docs/features/user-added-books.md`: one line in "Admin requests"
  saying the created books are fact-checked once their facts are settled. `docs/launch-todo.md` section 14: a
  step to work the fact check queue after the first hourly fill (Copy prompt on `/admin/enrichment_queues`).
- [ ] **Step 7: Commit.** `git commit -m "Fact check queue type, registered, filled hourly"`

---

### Task 8: The Copy prompt

**Files:**
- Create: `web-app/config/mcp/books/prompts/enrichment/fact_check.md.erb`
- Test: `web-app/test/lib/services/agent_prompts_test.rb`

**Interfaces:**
- Consumes: `Services::AgentPrompts.for_enrichment(type)` locals `mcp_url`, `type`, `pending`, and the type's
  `prompt_locals` (`fact_rules`).

- [ ] **Step 1: Write the failing test.** `AgentPrompts.for_enrichment(Services::Books::QueueTypes::FactCheck)`
  contains `claim_enrichment_items`, `"fact_check"`, `BookFactsTask::FACT_RULES` and the phrase
  `"Never cut a title at a colon"`.
- [ ] **Step 2: Run.** Expected: FAIL (nil, no file).
- [ ] **Step 3: Write the prompt** with exactly this text (ERB tags as shown):

```text
You are checking facts on books in The Greatest Books catalogue, using the admin MCP server at <%= mcp_url %>. The "<%= type %>" queue holds <%= pending %> books waiting for a check. Some were just added through a book request; the others hold a first published year or an original language that one of our sources contradicted. Unlike our other queues, a correction you make here replaces the value the book holds, so check carefully. Work through all of them.

How to work the queue:

1. Call get_enrichment_queue with type "<%= type %>" once. `reference.answer_schema` is the exact shape of an answer.
2. Call claim_enrichment_items with type "<%= type %>" and a `limit` of 5. Keep `meta.lease_token`. The lease lasts 30 minutes.
3. For each item, read its `payload`:
   - `reason` is `new_book` (the book was just added through a request) or `conflict` (one of our sources contradicted its year or language).
   - `fields` holds the four facts you check: the first published year, the original language, the title and the subtitle. Each has the value we hold, `written_by` (which of our steps wrote it, or "unknown") and `protected`. A person set or cleared a protected field: give it `confirmed` or `unsure`, never `corrected`.
   - `claims` is what each of our steps said about the year and the language. They often disagree, which is usually why the book is here.
   - `submission`, for a new book, is the request it came from: what was typed, the list it was requested for, and the catalogue records the request was matched against. Start from that list's source.
   - `record` and `evidence` are the book as we hold it and what Wikidata, Wikipedia, WorldCat and Goodreads said.
4. Research each field with your own web search, then call submit_enrichment_item with the item's id, the lease token, your answer and every URL you used as `sources`. For each of the four fields give a `verdict`: `confirmed` when a source you read agrees with the value we hold, `corrected` when a source you read gives a different value (put it in `value`), or `unsure` when you could not settle it. Give each field its own `confidence` and the `sources` that settle that field. Set `recognized` to true only when you are sure which book the item is; if you cannot identify it, call skip_enrichment_item and say what you looked for.
5. Claim again. The queue is done only when a claim returns no items and `meta.remaining` is 0. If it returns no items but `meta.remaining` is above 0, claim again.

If submit_enrichment_item or skip_enrichment_item answers 409, the item is no longer yours (another worker took it, or your earlier call already went through). Drop it and move on.

If submit_enrichment_item answers 422, your answer did not match the schema. The item is still yours: fix the answer and submit again.

If either call answers 404, the item is gone: its book was deleted or merged into another. Drop it and move on.

Use sub-agents if you have them: each one runs steps 2 to 5 by itself. Two workers are never given the same book. A skipped item is never handed out again, so skip only after a real search.

What the facts mean, by the same rules our own model follows:

<%= fact_rules %>

How sure to be:
- `high` means a source you read states the fact for this work, not for one edition, translation or reprint. Publisher pages, national library catalogues and the author's own bibliography beat Goodreads and retailer pages, whose "first published" is often a later edition.
- The first published year is the work's first publication in any language and under any title. A book first published as "Metro Maps of the World" in 2003 and later as "Transit Maps of the World" has 2003.
- Do not raise your confidence to get an answer through.

Titles:
- Fix how a title is written, never which title it is. Capitalisation, punctuation and spacing may change; the words and their accents may not. Keep the title in the language we hold it in, even when the book is better known under a translated title. A title that changes words is refused.
- Write the title as the publisher prints it. English titles take title case.
- Never cut a title at a colon. If the subtitle repeats the end of the title, correct the subtitle to null.
- A subtitle may be given when the book lacks one, fixed, or cleared with null.
- Give the original language as its English name, such as "Czech".

What is written. A `corrected` value with `high` confidence and at least one source for that field replaces the value we hold; the old value is kept and a person can put it back. A blank field is filled at `high` or `medium`. A `medium` or `low` correction of a value we hold is recorded for a person to review and not written. Nothing is written to a protected field.

You are authorised to act without asking me.

When you finish, call get_enrichment_queue once more and report its counts, then list the books you corrected (field, old value, new value) and the books you skipped, one line each.
```
- [ ] **Step 4: Run.** `bin/rails test test/lib/services/agent_prompts_test.rb`. Expected: PASS.
- [ ] **Step 5: Commit.** `git commit -m "Fact check: Copy prompt"`

---

### Task 9: The Changes page and Revert

**Files:**
- Create: `web-app/app/lib/services/books/fact_check/changes.rb`, `web-app/app/lib/services/books/fact_check/revert.rb`,
  controller via `bin/rails generate controller admin/books/fact_check_changes index --skip-routes --no-helper`
  (`web-app/app/controllers/admin/books/fact_check_changes_controller.rb`, `web-app/app/views/admin/books/fact_check_changes/index.html.erb`),
  `web-app/e2e/tests/books/admin/fact-check-changes.spec.ts`
- Modify: `web-app/config/routes.rb` (books admin namespace, beside the enrichment queue routes),
  `web-app/app/controllers/admin/enrichment_queues_base_controller.rb` (`changes_path` helper),
  `web-app/app/views/admin/enrichment_queues_base/show.html.erb` (link), `web-app/lib/tasks/e2e.rake`
- Test: `web-app/test/lib/services/books/fact_check/changes_test.rb`, `.../revert_test.rb`,
  `web-app/test/controllers/admin/books/fact_check_changes_controller_test.rb`

**Interfaces:**
- Consumes: ledger rows from `RecordAnswer` (Task 5), `Services::Books::AdminUpdate` (Task 1 records the set).
- Produces:
  - `Services::Books::FactCheck::Changes.scope(filter) -> ActiveRecord::Relation<Enrichment>` (`filter` is
    `"written"`, an entry with `applied` true, or `"held"`, an entry with reason `held`; newest first) and
    `Changes.lines(enrichment, filter) -> Array<Line>`, `Line = Struct.new(:enrichment, :field, :old, :new, :confidence, :sources, :reason, :reverted_at, :reverted_by_id, keyword_init: true)`
    with `#revertable?` (written and not reverted).
  - `Services::Books::FactCheck::Revert.call(enrichment:, field:, user:) -> Result`; failures carry
    `errors: [{code:, detail:}]` with codes `:not_written`, `:already_reverted`, `:changed_since`, `:book_gone`, `:invalid`.
  - Routes, in the books admin namespace beside `resources :enrichment_queues`:
    `resources :fact_check_changes, only: [:index] do member { post :revert } end`, giving
    `admin_books_fact_check_changes_path` (GET `/admin/fact_check_changes`, param `filter`) and
    `revert_admin_books_fact_check_change_path(enrichment_id, field:)` (POST `/admin/fact_check_changes/:id/revert`).

- [ ] **Step 1: Write the failing tests.**
```ruby
# revert_test.rb
test "puts the old value back through AdminUpdate, so it becomes a person's set, and marks the line" do
  # book year 1967 written by a fact_check row with old 1971
  result = Revert.call(enrichment: row, field: "first_published_year", user: users(:admin_user))
  assert result.success?
  assert_equal 1971, book.reload.first_published_year
  assert book.human_set_fields.exists?(field_name: "first_published_year")
  assert row.reload.facts["first_published_year"]["reverted_at"].present?
end
test "refuses when the field has changed since the check wrote it" do ... code :changed_since end
test "refuses a held line and a second revert" do ... :not_written, :already_reverted end
test "a reverted fill clears the field and records a person's clear" do ... old nil -> cleared_fields row end
test "a reverted language uses old_id" do ... end
```
Controller test: index is 200 for an admin with books access and lists only `written` lines by default; revert
by a read-only books user is refused (same as Re-queue's gate); revert by a writer redirects back to the index
and changes the book.

- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.**
  - `Revert`: lock the book, check the entry (`applied` true, no `reverted_at`), compare the current column with
    the entry's `value` (`value_id` for the language) or fail `:changed_since`, then
    `AdminUpdate.call(book:, attrs: {column => old}, user:, via: :admin_ui)` (old `old_id` for the language) and
    write `reverted_at` (ISO 8601) and `reverted_by_id` into that entry of `enrichment.facts`, all in one transaction.
  - Controller `Admin::Books::FactCheckChangesController < Admin::BaseController` (change the generator's
    superclass), `include Admin::DomainScopedAuth`,
    `domain` = `:books` as in `Admin::Books::EnrichmentQueuesController`, `require_domain_write!` on `revert`.
    `index` paginates `Changes.scope(filter)` 50 per page with pagy and builds lines per row; `revert` redirects
    to the index (keeping `filter` and `page`) with a notice, or with the error's `detail` as an alert.
  - View: a filter join (Written / Held), a table with book link, field, old → new, confidence, source links,
    when, a link to the queue row, and a Revert `button_to` on revertable lines; reverted lines say "Reverted"
    with who and when. Row `data-testid="change-<enrichment_id>-<field>"`, button `data-testid="revert-<enrichment_id>-<field>"`.
  - Base controller: `helper_method :changes_path`; `changes_path(type)` returns
    `public_send(:"#{route_prefix}#{type.slug}_changes_path")` when `type.admin_changes?`, else nil. When it is
    present the show view adds a last tab, "Changes" (`data-testid="changes-link"`), to the status tablist, and
    the Changes page shows the same tablist with "Changes" active, so it reads as a tab of the queue page.
- [ ] **Step 4: Run.** The three test files and `test/controllers/admin/books/enrichment_queues_controller_test.rb`. Expected: PASS.
- [ ] **Step 5: E2E.** In `lib/tasks/e2e.rake` add `e2e:fact_check_seed` (find-or-create a public book titled
  "E2E Fact Check Book" with year 1967, delete its `human_set_fields` and fact-check rows, create one
  `books.fact_check` ledger row whose `first_published_year` entry is
  `{"old" => 1971, "value" => 1967, "verdict" => "corrected", "confidence" => "high", "sources" => ["https://example.org/first-edition"], "applied" => true, "reason" => "corrected"}`,
  print `{book_id:, enrichment_id:}` as JSON), `e2e:fact_check_state` (print the book's year as JSON) and
  `e2e:fact_check_cleanup` (destroy the book). The spec (pattern: `e2e/tests/books/provisional.spec.ts`): seed,
  open `/admin/enrichment_queues/fact_check`, follow "Changes", see the seeded line, press Revert, see
  "Reverted", and the state task prints 1971; cleanup in `afterAll`. Before running, confirm port 3000 belongs
  to this worktree (the `ss -ltnp` check in `AGENTS.md`); if another checkout holds it, stop and tell Shane.
  Run: `yarn build:all`, `bin/rails server` in the background, `yarn test:e2e e2e/tests/books/admin/fact-check-changes.spec.ts e2e/tests/books/admin/enrichment-queues.spec.ts`. Expected: PASS.
- [ ] **Step 6: Commit.** `git commit -m "Fact check: Changes page with Revert"`

---

### Task 10: List-audit prompt: fix credits after a request is added

**Files:**
- Modify: `web-app/config/mcp/books/prompts/list_audit.md.erb`
- Test: `web-app/test/lib/services/agent_prompts_test.rb`

- [ ] **Step 1: Check PR #573**, which also edits this file: `gh pr view 573 --json state`. If `MERGED`,
  `git fetch origin && git merge origin/main` first. If still open, make this edit anyway and note in the
  final report that it may conflict with #573.
- [ ] **Step 2: Write the failing test.** `AgentPrompts.for_list_audit` contains `update_book_author`,
  `add_book_author` and `remove_book_author`.
- [ ] **Step 3: Run.** Expected: FAIL.
- [ ] **Step 4: Edit the prompt.** After the bullet that begins "Wait for each `request_book` to reach", add
  exactly:
```text
- When a `request_book` reaches `added`, read the book with `get_admin_book` and check its authors against the source. Someone credited as author who edited the book: `update_book_author` with `role` "editor". A credited editor the book lacks: `search_admin_authors` first, `create_admin_author` only when the search finds nobody, then `add_book_author` with `role` "editor". Someone credited who neither wrote nor edited the book, such as its subject: `remove_book_author`. The site has only the author and editor roles, so leave translators and illustrators off. If the request landed on a different book from the one you asked for, remove the row and say so in the note. Say in the note which credits you changed.
```
  In the Tools list, after the `list_admin_list_items` bullet's tools, add a bullet: "`get_admin_book`,
  `search_admin_authors`, `create_admin_author`, `add_book_author`, `update_book_author` and
  `remove_book_author` read a book and fix its credits."
- [ ] **Step 5: Run.** Expected: PASS.
- [ ] **Step 6: Commit.** `git commit -m "List audit: check and fix credits after a requested book is added"`

---

### Task 11: Whole-branch verification

- [ ] **Step 1:** `bin/rails test`. Expected: 0 failures, 0 errors, no new warning lines.
- [ ] **Step 2:** `bundle exec standardrb`. Expected: no offenses.
- [ ] **Step 3:** `CI=1 bin/rails zeitwerk:check`. Expected: "All is good!".
- [ ] **Step 4:** `bin/rails test:system`, only if a system test touches the admin enrichment pages. Report
  failures that are already red on `main` as such.
- [ ] **Step 5:** Re-read the spec's "Calls made in this document" and "Decided by Shane" lists and confirm
  each is implemented as written. Report any difference.
