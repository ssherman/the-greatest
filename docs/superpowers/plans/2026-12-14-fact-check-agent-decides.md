# Fact Check: The Agent Decides — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A fact-check agent's `corrected` verdict at high or medium confidence is written (including title fixes that change words), nothing is held for a person, and the 109 production corrections already stuck are written from the ledger.

**Architecture:** Extract the per-field decision out of `Services::Books::FactCheck::RecordAnswer` into `Services::Books::FactCheck::Decision`, loosen its rules, and have both `RecordAnswer` and a new one-off `Services::Books::FactCheck::ReplayHeld` service use it. The Changes page loses its Held filter. The prompt is rewritten to match.

**Tech Stack:** Rails 8, Minitest + Mocha, Playwright (one E2E spec edit), ERB prompt.

**Spec:** `docs/superpowers/specs/2026-12-14-fact-check-agent-decides-design.md`

All paths below are relative to `web-app/` unless they start with `docs/`. Run commands from `web-app/`.

## Global Constraints

- Written: `corrected` at confidence `high` or `medium`. Not written: `low` or missing confidence, reason `low_confidence`.
- Replacing a stored value needs at least one http(s) URL in that field's `sources`; otherwise reason `no_source`. A blank stored value is filled without a source (as today).
- The `different_title` check is removed. `in_title`, `human_set`, `no_match`, `unchanged`, `invalid`, `unrecognized` are unchanged.
- The reason `held` is no longer produced by new code. Old ledger rows keep their stored reasons.
- Fact-check writes go straight to the columns, never through `Services::Books::AdminUpdate`. Slugs unchanged; the old title is not added to `alternate_titles`.
- No `QueueTypes::FactCheck::VERSION` bump.
- The replay never overwrites a field whose column no longer holds the entry's `old` (`old_id` for the language), and never writes a protected field.
- Lint is `bundle exec standardrb`. Do not run brakeman. Do not run `bin/rails db:*` destructive tasks.

## Review Focus

1. A held entry whose field a person edited after the check: the replay must skip it as `changed_since`, not overwrite (Task 2 test).
2. Running the replay twice: the second run must find nothing to do (Task 2 test).
3. A replayed line must be revertable from the Changes page exactly like a normal written line, including the language (`value_id`) (Task 2 test).
4. One ledger row with two stuck fields where only one can be written: the other entry stays as it was, and the written one is not lost (Task 2 test).
5. The book was deleted since the check: the replay reports `book_gone` and carries on with the next entry (Task 2 test).

---

### Task 1: The decision rules and `RecordAnswer`

**Files:**
- Create: `app/lib/services/books/fact_check/decision.rb`
- Modify: `app/lib/services/books/fact_check/record_answer.rb` (move `decide` and its helpers out; update the class comment listing the decision order)
- Test: `test/lib/services/books/fact_check/decision_test.rb` (new), `test/lib/services/books/fact_check/record_answer_test.rb`

**Interfaces:**
- Produces: `Services::Books::FactCheck::Decision.call(book:, key:, check:, recognized:, protected_columns:) -> Hash` with keys `:applied` (Boolean), `:write` (the column value to store, present only when applied; the language **id** for `original_language`), `:reason` (String), `:language` (`Language` or nil). `key` is a `FIELDS` key string; `check` is a symbol-keyed hash `{verdict:, value:, confidence:, sources:}`; `protected_columns` is a Set of column names (from `Protection.for(book)`). Reads the book's current column values; writes nothing.
- `RecordAnswer` behaviour and its public interface are otherwise unchanged.

Decision order (first match wins), copied from the spec:
`unrecognized` → `human_set` → `invalid` verdict / `confirmed` / `unsure` → `invalid` value → `no_match` (language) → `unchanged` → `in_title` (subtitle) → `low_confidence` (confidence not `high`/`medium`) → `filled` (stored blank) → `corrected` (stored present, ≥1 URL source) → `no_source`.

`stored_form_of_title`, `normalized`, `source?` and `valid_value?` move with it as private methods.

- [ ] **Step 1: Write the failing tests**

In `decision_test.rb` (`module Services::Books::FactCheck; class DecisionTest < ActiveSupport::TestCase`), with a helper `decide(book, key, check, protected_columns: Set.new) = Decision.call(book:, key:, check:, recognized: true, protected_columns:)`:

```ruby
test "a medium correction of a stored value with a source is written" do
  book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
  d = decide(book, "first_published_year", {verdict: "corrected", value: 1924, confidence: "medium", sources: ["https://example.org/a"]})
  assert_equal [true, 1924, "corrected"], d.values_at(:applied, :write, :reason)
end

test "a low correction is not written" do
  book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
  d = decide(book, "first_published_year", {verdict: "corrected", value: 1924, confidence: "low", sources: ["https://example.org/a"]})
  assert_equal [false, "low_confidence"], d.values_at(:applied, :reason)
end

test "a missing confidence is not written" do
  book = ::Books::Book.create!(title: "From the Antipodes")
  d = decide(book, "first_published_year", {verdict: "corrected", value: 1950, confidence: nil, sources: []})
  assert_equal [false, "low_confidence"], d.values_at(:applied, :reason)
end

test "a correction of a stored value with no URL source is no_source" do
  book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
  d = decide(book, "first_published_year", {verdict: "corrected", value: 1924, confidence: "high", sources: ["a book I read"]})
  assert_equal [false, "no_source"], d.values_at(:applied, :reason)
end

test "a title correction that changes words is written" do
  book = ::Books::Book.create!(title: "GIRL OF INK & STARSGRAVE1")
  d = decide(book, "title", {verdict: "corrected", value: "The Girl of Ink & Stars", confidence: "high", sources: ["https://example.org/a"]})
  assert_equal [true, "The Girl of Ink & Stars", "corrected"], d.values_at(:applied, :write, :reason)
end

test "the decision writes nothing to the book" do
  book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
  decide(book, "first_published_year", {verdict: "corrected", value: 1924, confidence: "high", sources: ["https://example.org/a"]})
  assert_equal 1922, book.reload.first_published_year
end
```

In `record_answer_test.rb`, change these existing tests:
- `"a medium or low correction of a stored value is held"` → rename `"a medium correction is written and a low one is not"`: medium writes 1924 with reason `corrected` and outcome `applied`; low (on a fresh book) keeps 1922 with `[false, "low_confidence"]` and outcome `nothing_to_apply`.
- `"a high correction with no sources is held"` → rename `"a high correction with no sources is no_source"`; expect reason `no_source`.
- `"a blank year is not filled at low"` → expect reason `low_confidence`.
- `"a title with different words is refused"` → rename `"a title with different words is written"`; expect title `"Metro Maps of the World"`, reason `corrected`, slug unchanged, and `"Transit Maps of the World"` not in `alternate_titles`.
- `"a title that only adds accents is refused"` → rename `"a title that adds accents is written"`; expect `"Na vlnách TSF"`, reason `corrected`.
- `"a source that is blank or not a web URL does not count"` → expect reason `no_source` where it expects `held`.

Also add to `record_answer_test.rb`:

```ruby
test "no new row records the reason held" do
  book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
  row = record(book, first_published_year: corrected(1924, confidence: "low"), title: corrected("Other Words", sources: []))
  assert_not_includes row.facts.values.filter_map { it["reason"] if it.is_a?(Hash) }, "held"
end
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bin/rails test test/lib/services/books/fact_check/decision_test.rb test/lib/services/books/fact_check/record_answer_test.rb`
Expected: `DecisionTest` errors with `uninitialized constant ...Decision`; the changed `RecordAnswerTest` cases fail on `held` / `different_title`.

- [ ] **Step 3: Implement `Decision.call` in `app/lib/services/books/fact_check/decision.rb` and make `RecordAnswer#call` use it**

`RecordAnswer` calls `Decision.call(book:, key:, check:, recognized:, protected_columns:)` where it called `decide`, and keeps `entry_for`, `outcome`, the transaction and the ledger insert. Update both class comments to the new order.

- [ ] **Step 4: Run the tests to verify they pass**

Run: `bin/rails test test/lib/services/books/fact_check/`
Expected: all pass (Changes and Revert tests untouched so far still pass).

- [ ] **Step 5: Commit**

```bash
git add app/lib/services/books/fact_check/ test/lib/services/books/fact_check/
git commit -m "Write fact-check corrections at medium and title word changes"
```

---

### Task 2: Replaying the stuck corrections

**Files:**
- Create: `app/lib/services/books/fact_check/replay_held.rb`
- Create: `lib/tasks/books/fact_check.rake`
- Test: `test/lib/services/books/fact_check/replay_held_test.rb`, `test/lib/tasks/books_fact_check_rake_test.rb`

**Interfaces:**
- Consumes: `Decision.call` (Task 1), `Protection.for(book)`, `FIELDS`.
- Produces: `Services::Books::FactCheck::ReplayHeld.call(apply: false) -> Result` where `Result = Struct.new(:success?, :data, :errors, keyword_init: true)` and `data` is `{lines: Array<Line>, written: Integer, skipped: Integer}`, `Line = Struct.new(:enrichment_id, :book_id, :field, :old, :new, :outcome, :reason, keyword_init: true)`. `outcome` is `"written"`, `"would_write"` (dry run) or `"skipped"`; `reason` is the decision's reason when written, or one of `book_gone`, `protected`, `changed_since`, or the decision's non-writing reason when skipped.
- Rake: `bin/rails books:fact_check:replay_held` (dry run) and `APPLY=1 bin/rails books:fact_check:replay_held`.

Behaviour (spec section 4):
- Rows: `Enrichment.where(kind: RecordAnswer::KIND)` with a field entry whose `reason` is `held` or `different_title` (a `jsonb_path_exists` predicate like `Changes.scope`), oldest first, `find_each`.
- Per entry, in its own transaction: lock the enrichment, lock the book (`enrichable`; nil → `book_gone`). Skip `protected` when the column is in `Protection.for(book)`. Skip `changed_since` when the column no longer equals `entry["old"]` (for the language compare `original_language_id` with `entry["old_id"]`). Otherwise build `check = {verdict: entry["verdict"], value: entry["value"], confidence: entry["confidence"], sources: entry["sources"]}` and call `Decision.call(..., recognized: true, protected_columns:)`.
- When it writes and `apply` is true: `book.update!(column => decision[:write])` (direct column write, not `AdminUpdate`), then replace the entry in `facts` with `entry.merge("applied" => true, "reason" => decision[:reason], "value" => <stored value>, "replayed_at" => Time.current.iso8601)`, where `<stored value>` is `book.public_send(column)` after save, except for the language: `"value" => decision[:language].name, "value_id" => decision[:language].id`. Set the enrichment's `outcome` to `applied` when it was `nothing_to_apply`. `update!` the enrichment.
- `ActiveRecord::RecordInvalid` on the book save rolls that entry back and records `skipped` with reason `invalid`; the run continues.
- Dry run writes nothing and reports `would_write`.

The rake task prints one line per `Line` (`book <id> <field>: <old> -> <new> [<outcome> <reason>]`) and a totals line `Written: N, skipped: M` (or `Would write: N, skipped: M` on a dry run).

- [ ] **Step 1: Write the failing tests**

`replay_held_test.rb`, with a helper that creates a held ledger row on a book:

```ruby
def held_row(book, facts, outcome: :nothing_to_apply)
  book.enrichments.create!(kind: "books.fact_check", mode: :agent, provider: "agent", outcome: outcome, recognized: true, facts: facts)
end

def entry(old:, value:, reason: "held", confidence: "medium", sources: ["https://example.org/a"], **extra)
  {"old" => old, "value" => value, "verdict" => "corrected", "confidence" => confidence, "sources" => sources,
   "applied" => false, "reason" => reason}.merge(extra.stringify_keys)
end

test "a dry run writes nothing and reports would_write" do
  book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
  held_row(book, {"first_published_year" => entry(old: 1922, value: 1924)})
  result = ReplayHeld.call
  assert_equal 1922, book.reload.first_published_year
  assert_equal ["would_write"], result.data[:lines].map(&:outcome)
end

test "apply writes a held medium year and marks the entry written and replayed" do
  book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
  row = held_row(book, {"first_published_year" => entry(old: 1922, value: 1924)})
  ReplayHeld.call(apply: true)
  assert_equal 1924, book.reload.first_published_year
  e = row.reload.facts["first_published_year"]
  assert_equal [true, "corrected", 1924], e.values_at("applied", "reason", "value")
  assert e["replayed_at"].present?
  assert_equal "applied", row.outcome
end

test "apply writes a different_title correction" do
  book = ::Books::Book.create!(title: "Madame Tellier's Establisment")
  held_row(book, {"title" => entry(old: "Madame Tellier's Establisment", value: "Madame Tellier's Establishment", reason: "different_title", confidence: "high")})
  ReplayHeld.call(apply: true)
  assert_equal "Madame Tellier's Establishment", book.reload.title
end

test "a field edited since the check is skipped as changed_since" do
  book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1930)
  row = held_row(book, {"first_published_year" => entry(old: 1922, value: 1924)})
  result = ReplayHeld.call(apply: true)
  assert_equal 1930, book.reload.first_published_year
  assert_equal [["skipped", "changed_since"]], result.data[:lines].map { [it.outcome, it.reason] }
  assert_equal "held", row.reload.facts["first_published_year"]["reason"]
end

test "a protected field is skipped" do
  book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
  book.human_set_fields.create!(field_name: "first_published_year", set_via: :admin_ui)
  held_row(book, {"first_published_year" => entry(old: 1922, value: 1924)})
  assert_equal ["protected"], ReplayHeld.call(apply: true).data[:lines].map(&:reason)
  assert_equal 1922, book.reload.first_published_year
end

test "a low held entry stays unwritten" do
  book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
  held_row(book, {"first_published_year" => entry(old: 1922, value: 1924, confidence: "low")})
  assert_equal [["skipped", "low_confidence"]], ReplayHeld.call(apply: true).data[:lines].map { [it.outcome, it.reason] }
end

test "a second run finds nothing to do" do
  book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
  held_row(book, {"first_published_year" => entry(old: 1922, value: 1924)})
  ReplayHeld.call(apply: true)
  assert_empty ReplayHeld.call(apply: true).data[:lines]
end

test "two stuck fields on one row: the changed one is skipped, the other written" do
  book = ::Books::Book.create!(title: "Krakatit", subtitle: "edited since", first_published_year: 1922)
  row = held_row(book, {"first_published_year" => entry(old: 1922, value: 1924),
                        "subtitle" => entry(old: "a novel", value: "A Novel")})
  ReplayHeld.call(apply: true)
  assert_equal [1924, "edited since"], [book.reload.first_published_year, book.subtitle]
  assert_equal [true, false], row.reload.facts.values_at("first_published_year", "subtitle").map { it["applied"] }
end

test "a deleted book is reported as book_gone and the run continues" do
  gone = ::Books::Book.create!(title: "Gone", first_published_year: 1922)
  held_row(gone, {"first_published_year" => entry(old: 1922, value: 1924)})
  kept = ::Books::Book.create!(title: "Kept", first_published_year: 1922)
  held_row(kept, {"first_published_year" => entry(old: 1922, value: 1924)})
  gone.delete  # skips `dependent: :destroy`; enrichable has no FK, so the ledger row stays with a missing book
  result = ReplayHeld.call(apply: true)
  assert_includes result.data[:lines].map(&:reason), "book_gone"
  assert_equal 1924, kept.reload.first_published_year
end

test "a replayed line can be reverted, language included" do
  french = languages(:french)
  russian = languages(:russian)
  book = ::Books::Book.create!(title: "Krakatit", original_language: russian)
  row = held_row(book, {"original_language" => entry(old: "Russian", value: "French", old_id: russian.id, value_id: french.id)})
  ReplayHeld.call(apply: true)
  assert_equal french.id, book.reload.original_language_id
  result = Revert.call(enrichment: row.reload, field: "original_language", user: users(:admin_user))
  assert result.success?
  assert_equal russian.id, book.reload.original_language_id
end
```

`test/lib/tasks/books_fact_check_rake_test.rb` follows `books_alternate_titles_rake_test.rb` (load only `lib/tasks/books/fact_check.rake`):

```ruby
test "dry run by default" do
  ::Services::Books::FactCheck::ReplayHeld.expects(:call).with(apply: false).returns(result_with(lines: [], written: 0, skipped: 0))
  assert_output(/Would write: 0, skipped: 0/) { @task.invoke }
end

test "APPLY=1 writes" do
  ENV["APPLY"] = "1"
  ::Services::Books::FactCheck::ReplayHeld.expects(:call).with(apply: true).returns(result_with(lines: [], written: 2, skipped: 1))
  assert_output(/Written: 2, skipped: 1/) { @task.invoke }
ensure
  ENV.delete("APPLY")
end
```

(`result_with(**data)` builds a `ReplayHeld::Result` with `success?: true` and that `data`.)

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bin/rails test test/lib/services/books/fact_check/replay_held_test.rb test/lib/tasks/books_fact_check_rake_test.rb`
Expected: errors with `uninitialized constant ...ReplayHeld` and an undefined rake task.

- [ ] **Step 3: Implement `ReplayHeld.call(apply: false)` in `app/lib/services/books/fact_check/replay_held.rb` and the rake task in `lib/tasks/books/fact_check.rake`**

Class comment: one-off, written 2026-12-14 for the corrections the old rules held; dry run by default; reuses `Decision`.

- [ ] **Step 4: Run the tests to verify they pass**

Run: `bin/rails test test/lib/services/books/fact_check/ test/lib/tasks/books_fact_check_rake_test.rb`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add app/lib/services/books/fact_check/replay_held.rb lib/tasks/books/fact_check.rake test/lib/services/books/fact_check/replay_held_test.rb test/lib/tasks/books_fact_check_rake_test.rb
git commit -m "Add a one-off replay of held fact-check corrections"
```

---

### Task 3: Changes page without Held, the prompt, and docs

**Files:**
- Modify: `app/lib/services/books/fact_check/changes.rb` (drop `FILTERS` and the `filter` arguments: `Changes.scope` → applied fields only; `Changes.lines(enrichment)` → applied fields only; `Line#revertable?` → `reverted_at.blank?`)
- Modify: `app/controllers/admin/books/fact_check_changes_controller.rb` (drop `filter`/`@filter`; `revert` redirects to `admin_books_fact_check_changes_path(page: params[:page].presence)`)
- Modify: `app/views/admin/books/fact_check_changes/index.html.erb` (remove the `changes-filter` join; drop `filter:` from the Revert `params`; empty state reads "No changes.")
- Modify: `config/mcp/books/prompts/enrichment/fact_check.md.erb`
- Modify: `test/lib/services/books/fact_check/changes_test.rb`, `test/controllers/admin/books/fact_check_changes_controller_test.rb`, `test/lib/services/agent_prompts_test.rb`, `e2e/tests/books/admin/fact-check-changes.spec.ts`
- Modify: `docs/features/enrichment-queue.md` (the `books.fact_check` section and the "What an answer writes"/Changes bullets), `docs/manifest.yml` (its enrichment-queue entry only if the summary mentions held lines), `docs/superpowers/specs/2026-12-01-fact-check-queue-design.md` (one line under its title: "Amended by `2026-12-14-fact-check-agent-decides-design.md`: medium corrections and title word changes are written; nothing is held.")

**Interfaces:**
- Consumes: nothing new.
- Produces: `Changes.scope -> ActiveRecord::Relation`, `Changes.lines(enrichment) -> Array<Line>`.

Prompt changes (spec section 2), exact copy for the replaced passages:

Titles first bullet becomes:
> - Fix how a title is written, and fix which title it is when the one we hold is wrong: a typo, catalogue noise, a missing leading article. Keep the title in the language we hold it in, even when the book is better known under a translated title.

The "What is written" paragraph becomes:
> What is written. A `corrected` value at `high` or `medium` confidence is applied as you give it: it fills a field we hold no value for, and it replaces a value we hold when that field's `sources` include at least one http or https URL. The old value is kept and a person can put it back. A `low` correction is recorded and not written. When your sources do not settle a field, answer `unsure`; that is how you leave a value alone. Nothing is written to a protected field, and a language we do not list or a subtitle the title already ends with is recorded and not written.

The next paragraph becomes:
> Make every change through submit_enrichment_item. Do not edit these books with update_book or any other tool.

(The existing prompt test asserts `"http or https URLs"`; the new copy says "http or https URL". Update that assertion to the new wording.)

- [ ] **Step 1: Update the tests**

`changes_test.rb`: delete `"scope held holds rows with a held field"` and `"held lines come only from field keys and are not revertable"`; change `Changes.scope("written")` → `Changes.scope` and `Changes.lines(x, "written")` → `Changes.lines(x)`; add:

```ruby
test "lines skip held and other unapplied fields" do
  assert_equal ["first_published_year"], Changes.lines(@written).map(&:field)
  assert_empty Changes.lines(@held)
end
```

`fact_check_changes_controller_test.rb`: delete `"the held filter renders"`; change revert redirects to `assert_redirected_to admin_books_fact_check_changes_path`. Add:

```ruby
test "an old filter=held link still renders the written list" do
  sign_in_as(@admin, stub_auth: true)
  get admin_books_fact_check_changes_path(filter: "held")
  assert_response :success
end
```

`agent_prompts_test.rb`, in `"the fact check prompt carries the queue, the fact rules and the title rule"`: `"http or https URLs"` → `"http or https URL"`, and add `refute_includes prompt, "waits for a person"` and `refute_includes prompt, "the words and their accents may not"`.

`fact-check-changes.spec.ts`: rename the first test to `"lists the written line and not the held line, which has no filter"`; keep the first two expectations; replace the Held-filter block with `await expect(page.getByTestId("filter-held")).toHaveCount(0);`. The seed (`lib/tasks/e2e.rake` `fact_check_seed`) is unchanged: its held subtitle entry proves held lines are not listed.

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bin/rails test test/lib/services/books/fact_check/changes_test.rb test/controllers/admin/books/fact_check_changes_controller_test.rb test/lib/services/agent_prompts_test.rb`
Expected: failures on the `Changes.scope`/`lines` arity, the redirect path, and the prompt assertions.

- [ ] **Step 3: Implement the Changes, controller, view and prompt changes listed under Files**

- [ ] **Step 4: Run the tests to verify they pass**

Run: `bin/rails test test/lib/services/books/fact_check/ test/controllers/admin/books/fact_check_changes_controller_test.rb test/lib/services/agent_prompts_test.rb test/lint/`
Expected: all pass (the lint tests include `docs_manifest_test.rb`).

- [ ] **Step 5: Update the docs listed under Files**

In `docs/features/enrichment-queue.md`: the "What an answer writes" bullet of `books.fact_check` states the new rules (Global Constraints, first four lines); the Changes page bullet drops Held and says held lines are not listed; add a bullet for `bin/rails books:fact_check:replay_held` (dry run, `APPLY=1`, what it skips); line 265's "Fact check is the one type that overwrites" stays.

- [ ] **Step 6: Commit**

```bash
git add app/lib/services/books/fact_check/changes.rb app/controllers/admin/books/fact_check_changes_controller.rb app/views/admin/books/fact_check_changes/index.html.erb config/mcp/books/prompts/enrichment/fact_check.md.erb test/ e2e/tests/books/admin/fact-check-changes.spec.ts ../docs/
git commit -m "Drop the fact check Held tab and tell the agent its corrections are applied"
```

---

### Task 4: Full verification

- [ ] **Step 1: Full suite and lint**

Run: `bin/rails test` then `bundle exec standardrb`
Expected: 0 failures, 0 errors, no new warning lines; standardrb clean.

- [ ] **Step 2: E2E for the Changes page**

Build and start the app (`yarn build:all`, `bin/rails server`), confirm port 3000 belongs to this worktree with the check in `AGENTS.md`, then run `yarn test:e2e e2e/tests/books/admin/fact-check-changes.spec.ts`.
Expected: all tests pass. If another checkout holds port 3000, stop and tell Shane; do not kill it.

- [ ] **Step 3: Dry run against development**

Run: `bin/rails books:fact_check:replay_held`
Expected: it prints lines and a `Would write: N, skipped: M` total and changes nothing (the development database may hold few or no fact-check rows; zero is a valid result).

The production run (dry run, read, then `APPLY=1`, inside the worker container) happens after merge and deploy, by Shane or with his go-ahead. Expected there: about 109 lines, nearly all `would_write`.
