# Admin-editable word count, page range and author gender Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Admins (by hand and through the admin MCP tools) can set a book's word count and page range and an author's gender, and a book's length always follows its word count and page range.

**Architecture:** The admin edit pages and the admin REST API (which the MCP tools are generated from) already share one save service per record (`Services::Books::AdminUpdate`, `Services::Books::Authors::AdminUpdate`). Add the fields there, in the API field lists and resources, and in the edit forms; move the length re-derivation rule into `Books::Book` so every writer gets it.

**Tech Stack:** Rails 8, Minitest + fixtures, Alba resources, OpenAPI YAML (`config/api/v1/admin_openapi.yaml`), ERB + daisyUI 5, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-07-admin-editable-length-and-gender-design.md`

## Global Constraints

- All commands run from `web-app/` in this worktree (`/home/shane/dev/the-greatest/.claude/worktrees/admin-length-gender-fields/web-app`).
- Page range format: `/\A\d+(-\d+)?\z/` (a number or a range, e.g. `300` or `250-350`). Error text: `must be a number or a range, e.g. 300 or 250-350`.
- Word count: a whole number from 1 to 2,147,483,647, or blank. Error text: `must be a whole number greater than 0`.
- Gender values: `male`, `female`, `non_binary`, `unspecified`, or null.
- Page range wins over word count in `Books::BookLength` (unchanged).
- daisyUI 5: `fieldset`/`label`/bare `input`/`select`; never `form-control`, `label-text`, `input-bordered`, `select-bordered`.
- Controller tests assert behavior, never copy/markup. `assert_nil` not `assert_equal nil`.
- Lint with `bundle exec standardrb`, never `bin/rubocop`. No brakeman.
- No schema change, so no migration and no annotaterb run is needed. If a model's annotation block shows a diff anyway, run `bundle exec annotaterb models` and keep only lines for columns in this branch's `schema.rb`.

## Review Focus

1. **Existing legacy page ranges.** 2,253 books hold values like `"224 pages"` or `"24–32"` that fail the format. Saving such a book's edit form unchanged (editing only its title) must still succeed: format checks apply only when the value changes. Test in Task 2.
2. **Ten books have `word_count <= 0`.** Book merges copy blank-fillable fields, `word_count` among them. The new rules must not add a model validation that would make such a merge fail. Validation lives in the admin save service only. Task 2's test pins "an unchanged non-positive word_count does not block a save".
3. **Unparseable source on a book with a length.** Changing page range to something `BookLength` cannot parse (e.g. `"224 pages"` written by a merge) must keep the existing length, not wipe it. Test in Task 1.
4. **Explicit length in the same save.** A save that sets `book_length` itself together with page range (book merges do this) keeps the explicit length. Test in Task 1 (existing test kept).
5. **Clearing via the HTML form.** Emptying the word count field on the edit page records a cleared field so enrichment does not refill it. Test in Task 2 (admin controller).

---

### Task 1: Length follows word count and page range on every save

**Files:**
- Modify: `app/lib/books/book_length.rb` (add `PAGE_RANGE`)
- Modify: `app/lib/services/books/apply_book_facts.rb:16` (`PAGE_RANGE = ::Books::BookLength::PAGE_RANGE`)
- Modify: `app/models/books/book.rb:162-163` (callback condition), `:200-208` (delete the `correction_applied` override), `:309-311` (`derive_book_length`)
- Test: `test/models/books/book_test.rb`, `test/lib/books/book_length_test.rb` (if it exists; otherwise only the model test)

**Interfaces:**
- Produces: `Books::BookLength::PAGE_RANGE` (Regexp `/\A\d+(-\d+)?\z/`), used by Task 2.
- Produces: the rule "saving a book whose `page_range` or `word_count` changed, and whose `book_length` did not change in the same save, re-derives `book_length`; if the derived value is nil while either source is present, the existing length is kept".

- [ ] **Step 1: Write the failing tests** in `test/models/books/book_test.rb`

Replace the three `correction_applied` tests (lines ~394-416) and the test `"an explicit book_length survives a later unrelated page_range update"` (line ~213) with:

```ruby
test "re-derives an existing book_length when page_range changes" do
  book = Books::Book.create!(title: "Re-derive Pages", page_range: "1-10", book_length: :very_long)
  book.update!(page_range: "200-400")
  assert_equal "medium", book.reload.book_length
end

test "re-derives an existing book_length when word_count changes and there is no page_range" do
  book = Books::Book.create!(title: "Re-derive Words", word_count: 286_000)
  assert_equal "very_long", book.book_length
  book.update!(word_count: 82_500)
  assert_equal "medium", book.reload.book_length
end

test "page_range still wins when word_count changes" do
  book = Books::Book.create!(title: "Pages Win", page_range: "200-400")
  book.update!(word_count: 500_000)
  assert_equal "medium", book.reload.book_length
end

test "keeps the existing length when the new page_range cannot be parsed" do
  book = Books::Book.create!(title: "Unparseable", page_range: "300", book_length: :medium)
  book.update!(page_range: "224 pages")
  assert_equal "medium", book.reload.book_length
end

test "clears book_length when both sources are cleared" do
  book = Books::Book.create!(title: "Both Cleared", page_range: "300", word_count: 80_000)
  book.update!(page_range: nil, word_count: nil)
  assert_nil book.reload.book_length
end

test "an explicit book_length set in the same save as page_range is kept" do
  book = Books::Book.create!(title: "Explicit Same Save", page_range: "300")
  book.update!(page_range: "1-10", book_length: :very_long)
  assert_equal "very_long", book.reload.book_length
end
```

Keep the existing tests `"does not overwrite an explicitly set book_length"` (create with both) and `"does not derive book_length on save when neither source column changed"`; they must still pass.

- [ ] **Step 2: Run them to see them fail**

Run: `bin/rails test test/models/books/book_test.rb`
Expected: the new re-derive tests FAIL (length unchanged); the removed `correction_applied` tests are gone.

- [ ] **Step 3: Implement**

- `Books::BookLength::PAGE_RANGE = /\A\d+(-\d+)?\z/`; point `ApplyBookFacts::PAGE_RANGE` at it.
- In `Books::Book`: `before_validation :derive_book_length, if: -> { (page_range_changed? || word_count_changed?) && !book_length_changed? }`.
- `derive_book_length`: compute `Books::BookLength.call(page_range:, word_count:)`; return without assigning when the result is nil and `page_range.present? || word_count.present?`; otherwise assign it.
- Delete `Books::Book#correction_applied` and its comment. `Correctable#correction_applied` (the no-op default) stays, and `Services::Corrections::Applier` keeps calling it.
- Update the comment above the callback to state the new rule and why (any writer — admin edit, API, corrections, enrichment — keeps length consistent; unparseable legacy text keeps the stored length).

- [ ] **Step 4: Run the model, applier and length tests**

Run: `bin/rails test test/models/books/book_test.rb test/lib/services/corrections/applier_test.rb test/models/concerns/correctable_test.rb test/lib/services/books/apply_book_facts_test.rb test/lib/books/book/merger_test.rb`
Expected: PASS, including the applier's `"clears book_length so a page_range correction re-derives it"`. (If a listed file does not exist, drop it from the command.)

- [ ] **Step 5: Commit**

```bash
git add app/lib/books/book_length.rb app/lib/services/books/apply_book_facts.rb app/models/books/book.rb test/models/books/book_test.rb
git commit -m "Re-derive book length whenever word count or page range changes"
```

---

### Task 2: Admin book save and edit page take word count and page range

**Files:**
- Modify: `app/models/cleared_field.rb:29` (`"Books::Book" => %w[subtitle first_published_year original_language_id page_range word_count]`)
- Modify: `app/lib/services/books/admin_update.rb` (`.call` validates and normalizes the two fields before `persist`)
- Modify: `app/controllers/admin/books/books_controller.rb:153-157` (permit `:page_range, :word_count`)
- Modify: `app/views/admin/books/books/_form.html.erb` (two fields after Original Language)
- Modify: `app/views/admin/books/books/show.html.erb:49-55` (Basic Information gains Page Range, Word Count, Length)
- Test: `test/models/cleared_field_test.rb:35`, `test/lib/services/books/admin_update_test.rb`, `test/controllers/admin/books/books_controller_test.rb`, `e2e/tests/books/admin/books.spec.ts`

**Interfaces:**
- Consumes: `Books::BookLength::PAGE_RANGE` (Task 1).
- Produces: `Services::Books::AdminUpdate.call(book:, attrs:, user:, via:, explicit_nulls: [])` now accepts `"page_range"` (String or nil) and `"word_count"` (Integer, numeric String, or nil). On a bad changed value it returns `Result(success?: false, data: {code: :invalid, record: book}, errors: book.errors.full_messages)` with the error on `book.errors[:page_range]` / `[:word_count]`, and writes nothing. Task 3's API relies on this for its 422.

- [ ] **Step 1: Write the failing tests**

`test/models/cleared_field_test.rb`: expected Books::Book list becomes `%w[subtitle first_published_year original_language_id page_range word_count]`.

`test/lib/services/books/admin_update_test.rb` (uses the file's `call(attrs)` helper, `@book = war_and_peace`):

```ruby
test "sets word_count and page_range and re-derives the length" do
  result = call({"word_count" => 216_000, "page_range" => " 400 "})
  assert result.success?
  @book.reload
  assert_equal [216_000, "400", "moderate"], [@book.word_count, @book.page_range, @book.book_length]
  assert_equal %w[page_range word_count].sort, result.data[:changed].sort
end

test "a numeric string word_count from the edit form is accepted" do
  assert call({"word_count" => "216000"}).success?
  assert_equal 216_000, @book.reload.word_count
end

test "refuses a changed page_range that is not a number or range and writes nothing" do
  @book.update!(page_range: "300")
  result = call({"page_range" => "about 300", "title" => "Changed"})
  refute result.success?
  assert_equal ["Page range must be a number or a range, e.g. 300 or 250-350"], result.errors
  assert_equal ["300", "War and Peace"], [@book.reload.page_range, @book.title]
end

test "refuses a changed word_count of zero, a negative, a non-number or one past the column" do
  [0, -5, "lots", 2_147_483_648].each do |bad|
    result = call({"word_count" => bad})
    refute result.success?, bad.inspect
    assert_equal ["Word count must be a whole number greater than 0"], result.errors
  end
end

test "an unchanged legacy page_range does not block saving another field" do
  @book.update_columns(page_range: "224 pages")
  assert call({"page_range" => "224 pages", "title" => "Renamed"}).success?
end

test "an unchanged non-positive word_count does not block saving another field" do
  @book.update_columns(word_count: 0)
  assert call({"word_count" => "0", "title" => "Renamed"}).success?
end

test "clearing word_count records a cleared field and enrichment then leaves it blank" do
  @book.update!(word_count: 286_000)
  assert call({"word_count" => nil}).success?
  assert @book.cleared_fields.exists?(field_name: "word_count")

  facts = {word_count: {value: 300_000, confidence: "high"}}
  Services::Books::ApplyBookFacts.call(book: @book, facts: facts, citations: [], description: nil)
  assert_nil @book.reload.word_count
end
```

(Check the fixture's real title with `sed -n '/^war_and_peace:/,/^$/p' test/fixtures/books/books.yml` and use it in the "writes nothing" assertion.)

`test/controllers/admin/books/books_controller_test.rb` (admin signed in as in the file's existing update tests):

```ruby
test "update saves word_count and page_range from the form" do
  patch admin_books_book_path(@book), params: {books_book: {word_count: "216000", page_range: "400"}}
  assert_redirected_to admin_books_book_path(@book)
  assert_equal [216_000, "400"], [@book.reload.word_count, @book.page_range]
end

test "update re-renders with 422 for a bad page_range" do
  patch admin_books_book_path(@book), params: {books_book: {page_range: "about 400"}}
  assert_response :unprocessable_entity
end

test "emptying word_count in the form records a cleared field" do
  @book.update!(word_count: 286_000)
  patch admin_books_book_path(@book), params: {books_book: {word_count: ""}}
  assert_nil @book.reload.word_count
  assert @book.cleared_fields.exists?(field_name: "word_count")
end
```

(Use the book variable and sign-in the file's existing `update` tests use.)

- [ ] **Step 2: Run to see them fail**

Run: `bin/rails test test/models/cleared_field_test.rb test/lib/services/books/admin_update_test.rb test/controllers/admin/books/books_controller_test.rb`
Expected: FAIL (fields unpermitted/unvalidated, CLEARABLE list differs).

- [ ] **Step 3: Implement**

- `ClearedField::CLEARABLE["Books::Book"]` gains `page_range word_count` (in that order).
- `Services::Books::AdminUpdate.call`: stringify `attrs`; if `"page_range"` is present, strip it and turn blank into nil; if `"word_count"` is present, turn a blank String into nil and a String of plain digits (`/\A\d+\z/`) into an Integer. Then, only for a key whose normalized value differs from the book's stored value: page range must match `::Books::BookLength::PAGE_RANGE`; word count must be an Integer in `1..2_147_483_647` (anything else, such as `"lots"`, fails). On failure add the error to `book.errors` with the Global Constraints text and return the failure Result described in Interfaces without calling `persist`. `persist` and the author path are unchanged.
- Permit `:page_range, :word_count` in `book_params`.
- Form: two fields in the same `fieldset`/`label` pattern as First Published Year. Word Count: `f.number_field :word_count, min: 1, step: 1`. Page Range: `f.text_field :page_range, placeholder: "300 or 250-350"`. Each shows its `@book.errors[...]` the same way the year field does.
- Show page Basic Information: `Page Range` (`@book.page_range.presence || "—"`), `Word Count` (`number_with_delimiter(@book.word_count)` or "—"), `Length` (`@book.book_length&.humanize || "—"`).

- [ ] **Step 4: Add the E2E test** in `e2e/tests/books/admin/books.spec.ts`, following `"edits a book's title"`:

```ts
test("edits a book's word count and page range", async ({ page }) => {
  const title = `E2E Length Book ${Date.now()}`;
  await page.goto("/admin/books/new");
  await page.locator('input[name="books_book[title]"]').fill(title);
  await page.getByRole("button", { name: "Create Book" }).click();
  await expect(page.getByRole("heading", { name: title })).toBeVisible();

  await page.getByRole("link", { name: "Edit", exact: true }).click();
  await page.locator('input[name="books_book[word_count]"]').fill("216000");
  await page.locator('input[name="books_book[page_range]"]').fill("400");
  await page.getByRole("button", { name: "Update Book" }).click();
  await expect(page).not.toHaveURL(/\/edit/);
  await expect(page.getByText("216,000")).toBeVisible();
  await expect(page.getByText("Moderate", { exact: true })).toBeVisible();
});
```

- [ ] **Step 5: Run the unit tests and the lint**

Run: `bin/rails test test/models/cleared_field_test.rb test/lib/services/books/admin_update_test.rb test/controllers/admin/books/books_controller_test.rb test/lint/daisyui_v4_classes_test.rb && bundle exec standardrb`
Expected: PASS, no offenses.

- [ ] **Step 6: Commit**

```bash
git add app/models/cleared_field.rb app/lib/services/books/admin_update.rb app/controllers/admin/books/books_controller.rb app/views/admin/books/books test e2e/tests/books/admin/books.spec.ts
git commit -m "Let admins set a book's word count and page range"
```

---

### Task 3: update_book and get_admin_book carry word count, page range and length

**Files:**
- Modify: `app/controllers/api/v1/admin/books/books_controller.rb:15-19` (`FIELDS`)
- Modify: `app/lib/api/v1/admin/books/book_detail_resource.rb` (attributes)
- Modify: `config/api/v1/admin_openapi.yaml` (`AdminBookDetail`, `AdminBookUpdateRequest`, and the get/update book operation descriptions near lines 207-251)
- Test: `test/controllers/api/v1/admin/books/books_controller_test.rb`

**Interfaces:**
- Consumes: Task 2's `AdminUpdate` validation and `CLEARABLE` entries.
- Produces: `FIELDS` gains `"page_range" => :string_or_null, "word_count" => :count_or_null`. `BookDetailResource` emits `page_range`, `word_count`, `book_length` after `first_published_year` (and the OpenAPI order matches).

- [ ] **Step 1: Write the failing tests** (file helpers `patch_book`, `json`, `assert_api_response_conform`):

```ruby
test "update sets word_count and page_range and returns the re-derived length" do
  patch_book({word_count: 216_000, page_range: "400"})
  assert_api_response_conform(status: 200, api: :admin)
  assert_equal [216_000, "400", "moderate"], json[:data].values_at(:word_count, :page_range, :book_length)
  assert_equal %w[page_range word_count], json[:changed].sort
end

test "null on word_count clears it and lists it in cleared_fields" do
  @war.update!(word_count: 286_000)
  patch_book({word_count: nil})
  assert_api_response_conform(status: 200, api: :admin)
  assert_nil @war.reload.word_count
  assert_includes json[:data][:cleared_fields], "word_count"
end

test "a malformed page_range or a zero word_count is a 422 and writes nothing" do
  [{page_range: "about 400"}, {word_count: 0}].each do |body|
    patch_book(body)
    assert_response :unprocessable_entity
  end
  assert_equal [nil, nil], [@war.reload.page_range, @war.word_count]
end

test "a word_count of the wrong JSON type is a 400" do
  patch_book({word_count: "216000"})
  assert_response :bad_request
end
```

(Check the fixture's starting `page_range`/`word_count`; if not nil, compare to those values instead.) Also extend the existing `"show returns every editable field..."` test to assert the three new keys are present.

- [ ] **Step 2: Run to see them fail**

Run: `bin/rails test test/controllers/api/v1/admin/books/books_controller_test.rb`
Expected: FAIL (unknown field 422 / missing keys).

- [ ] **Step 3: Implement**

- Add the two `FIELDS` entries.
- `BookDetailResource`: `attributes :page_range, :word_count, :book_length` right after `first_published_year`; update its header comment if it says "exactly the fields update_book takes" (book_length is read-only, so say so).
- OpenAPI `AdminBookDetail.data`: add to `required` and `properties`: `page_range: {type: [string, "null"]}`, `word_count: {type: [integer, "null"]}`, `book_length: {type: [string, "null"], enum: [very_short, short, medium, moderate, long, very_long, null], description: "Derived from page_range, or from word_count when there is no page range. Read-only."}`.
- `AdminBookUpdateRequest`: `page_range: {type: [string, "null"], description: "A number or a range, e.g. 300 or 250-350."}`, `word_count: {type: [integer, "null"], minimum: 1, maximum: 2147483647}`.
- Operation descriptions for get_admin_book and update_book: add `page_range` and `word_count` to the field lists, add them to the fields clearable with `null`, say `book_length` is returned and re-derived from them, and that a malformed page range or a word count below 1 is a 422.

- [ ] **Step 4: Run the API, contract and MCP tests**

Run: `bin/rails test test/controllers/api/v1/admin/books/books_controller_test.rb test/integration/api/v1/admin_contract_coverage_test.rb test/lib/mcp/sites/books_test.rb`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/controllers/api/v1/admin/books/books_controller.rb app/lib/api/v1/admin/books/book_detail_resource.rb config/api/v1/admin_openapi.yaml test/controllers/api/v1/admin/books/books_controller_test.rb
git commit -m "Add word count and page range to update_book and get_admin_book"
```

---

### Task 4: Author gender on the edit page, update_author and get_admin_author

**Files:**
- Modify: `app/controllers/api/v1/admin/field_update.rb` (new `:enum_or_null` type; `unknown_reference` skips nil enum values)
- Modify: `app/controllers/api/v1/admin/books/authors_controller.rb:19-23` (`FIELDS`), `:40` (`enums:` gains `"gender" => ::Books::Author.genders.keys`)
- Modify: `app/lib/api/v1/admin/books/author_detail_resource.rb` (`gender` after `death_year`)
- Modify: `config/api/v1/admin_openapi.yaml` (`AdminAuthorDetail`, `AdminAuthorUpdateRequest`, get/update author descriptions near lines 299-343)
- Modify: `app/controllers/admin/books/authors_controller.rb:131` (permit `:gender`)
- Modify: `app/views/admin/books/authors/_form.html.erb` (select after Kind), `app/views/admin/books/authors/show.html.erb:33-37` (Gender row)
- Test: `test/controllers/api/v1/admin/books/authors_controller_test.rb`, `test/controllers/admin/books/authors_controller_test.rb`, `e2e/tests/books/admin/authors.spec.ts`

**Interfaces:**
- Produces: `FieldUpdate#typed_value!` type `:enum_or_null` — nil passes through as nil; anything else must be a String (else `Api::Page::InvalidParameter`, a 400). `unknown_reference` checks enum membership only for non-nil values. `:enum` (used by `kind`, `book_kind`) is unchanged and still refuses nil.
- Gender is not added to `ClearedField::CLEARABLE` (spec: nil just means unknown).

- [ ] **Step 1: Write the failing tests**

API (`patch_author`, `@tolstoy`):

```ruby
test "update sets and clears gender" do
  patch_author({gender: "male"})
  assert_api_response_conform(status: 200, api: :admin)
  assert_equal ["male", ["gender"]], [json[:data][:gender], json[:changed]]

  patch_author({gender: nil})
  assert_api_response_conform(status: 200, api: :admin)
  assert_nil @tolstoy.reload.gender
end

test "an unknown gender is a 422 and a non-string is a 400" do
  patch_author({gender: "robot"})
  assert_response :unprocessable_entity
  patch_author({gender: 1})
  assert_response :bad_request
end

test "null kind is still refused" do
  patch_author({kind: nil})
  assert_response :bad_request
end
```

(Check the fixture's starting gender; if it is already `male`, set `female` in the first patch.) Extend the existing show test to assert `gender` is present.

Admin HTML (sign-in as the file's update tests do):

```ruby
test "update saves gender from the form and a blank choice clears it" do
  patch admin_books_author_path(@author), params: {books_author: {gender: "female"}}
  assert_equal "female", @author.reload.gender
  patch admin_books_author_path(@author), params: {books_author: {gender: ""}}
  assert_nil @author.reload.gender
end
```

- [ ] **Step 2: Run to see them fail**

Run: `bin/rails test test/controllers/api/v1/admin/books/authors_controller_test.rb test/controllers/admin/books/authors_controller_test.rb`
Expected: FAIL.

- [ ] **Step 3: Implement** as in Interfaces and Files. Form: `f.select :gender, ::Books::Author.genders.keys.map { |g| [g.humanize, g] }, {include_blank: "Unknown"}, class: "select w-full"` in the Kind field's `fieldset`/`label` pattern. Show page: `Gender` row, `@author.gender&.humanize || "—"`. OpenAPI: `gender: {type: [string, "null"], enum: [male, female, non_binary, unspecified, null]}` in both schemas (added to the detail's `required`); descriptions list `gender` among the editable fields and say `null` sets it to unknown (enrichment may then fill it) — unlike the years, it is not recorded as cleared.

- [ ] **Step 4: Add the E2E test** in `e2e/tests/books/admin/authors.spec.ts`, following `"edits an author's name"`: create an author, Edit, `page.locator('select[name="books_author[gender]"]').selectOption("female")`, Update Author, then `await expect(page.getByText("Female", { exact: true })).toBeVisible()`.

- [ ] **Step 5: Run the tests and the lint**

Run: `bin/rails test test/controllers/api/v1/admin/books/ test/controllers/admin/books/authors_controller_test.rb test/integration/api/v1/admin_contract_coverage_test.rb test/lib/mcp/sites/books_test.rb test/lint/daisyui_v4_classes_test.rb && bundle exec standardrb`
Expected: PASS, no offenses.

- [ ] **Step 6: Commit**

```bash
git add app/controllers/api/v1/admin app/lib/api/v1/admin/books/author_detail_resource.rb config/api/v1/admin_openapi.yaml app/controllers/admin/books/authors_controller.rb app/views/admin/books/authors test e2e/tests/books/admin/authors.spec.ts
git commit -m "Let admins set an author's gender"
```

---

### Task 5: Agent guidance, docs and full verification

**Files:**
- Modify: `config/mcp/books/prompts/corrections.md.erb` (house rules)
- Modify: `config/mcp/books/admin_usage.md` (if it lists update_book/update_author fields)
- Modify: `docs/features/mcp-server.md` (update_book/update_author field lists, if present)
- Test: any test that snapshots the corrections prompt (`grep -rln "corrections.md" test`)

- [ ] **Step 1: Update the corrections prompt.** Add to "House rules": word count and page range are set with `update_book`, and gender with `update_author`, so a notes-only correction about them is fixed there and then resolved with no accepted fields and a note. A word or page count should be close, not exact: when sources disagree, a round figure between the published counts is right (e.g. 216,000 for counts of 214,872 and 217,771). Page range takes a number or a range like `250-350`, never words.
- [ ] **Step 2: Update `admin_usage.md` and `docs/features/mcp-server.md`** wherever they enumerate the update_book/update_author fields, and add a line to `docs/features/mcp-server.md` (or the books feature doc that describes book length, if one does: `grep -rln book_length docs/features`) stating that length is re-derived whenever word count or page range changes.
- [ ] **Step 3: Run the prompt tests**: `bin/rails test $(grep -rln "corrections.md\|admin_usage" test)`. Expected: PASS.
- [ ] **Step 4: Full suite and lint**: `bin/rails test && bundle exec standardrb`. Expected: 0 failures, 0 errors, no new warning lines, no offenses.
- [ ] **Step 5: E2E.** `yarn build:all`, then check port 3000 is free or this worktree's (AGENTS.md snippet); if another checkout holds it, stop and tell the user. Start `bin/rails server`, then `yarn test:e2e e2e/tests/books/admin/books.spec.ts e2e/tests/books/admin/authors.spec.ts`. Expected: PASS.
- [ ] **Step 6: Commit**

```bash
git add config/mcp/books docs/features
git commit -m "Tell agents word count, page range and gender are editable"
```

## After deploy (not part of this branch)

Run correction #153 again: `update_book` book 2 with `word_count: 216000`, then `resolve_correction` with no accepted fields and a note citing the Accelerated Reader (214,872) and district list (217,771) counts.
