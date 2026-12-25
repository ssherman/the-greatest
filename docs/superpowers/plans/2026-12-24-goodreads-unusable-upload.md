# Goodreads Unusable Upload Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Refuse a Goodreads file with no usable row at the upload, and tell members when a row's only fault is a missing Book Id.

**Architecture:** `ValidateUpload` already has every parsed `ExportRow`; it gains one more refusal. `ImportSummary` picks a row's reason from the error `ParseRows` stored on it. Both compare against one new constant on `ExportRow`.

**Tech Stack:** Rails 8.1, Minitest.

**Spec:** `docs/superpowers/specs/2026-12-24-goodreads-unusable-upload-design.md`

## Global Constraints

- Run Rails commands from `web-app/`, prefixed `mise exec --`. Lint with `bundle exec standardrb`. Do not run brakeman.
- No migration. No change to parsing, matching, approval, emails or the legacy replay.
- The stored row error stays exactly `no Goodreads book id`; production rows already hold it.
- Copy, verbatim:
  - `None of the books in that file has a Goodreads Book Id, so we can't tell which books they are. Upload the CSV file Goodreads gives you, without changing it.`
  - `We couldn't read any of the books in that file. Upload the CSV file Goodreads gives you, without changing it.`
  - `This row has no Goodreads Book Id`

## Review Focus

- One good row among bad ones: the file is still accepted (Task 1).
- A Book Id column filled with something that is not an id (`n/a`): treated as missing (Task 1).
- Rows bad for different reasons: the general message, not the Book Id one (Task 1).
- A refused file must not use up one of the day's three imports (Task 1: no import row is created).
- A blank row, which also lacks an id, still reads "blank or damaged" (Task 2).

---

### Task 1: Refuse a file with no usable row

**Files:**
- Modify: `web-app/app/lib/books/goodreads/export_row.rb` (`errors`)
- Modify: `web-app/app/lib/services/books/goodreads_imports/validate_upload.rb` (`call`, class comment)
- Modify: `docs/features/goodreads-import.md` ("Upload" bullets under Member import)
- Test: `web-app/test/lib/services/books/goodreads_imports/validate_upload_test.rb`
- Test: `web-app/test/controllers/books/my/goodreads_imports_controller_test.rb`

**Interfaces:**
- Consumes: `ExportRow#valid?`, `ExportRow#errors -> Array<String>`
- Produces: `Books::Goodreads::ExportRow::NO_BOOK_ID = "no Goodreads book id"`, returned by `errors` in place of the literal; `ValidateUpload::NO_BOOK_IDS` and `ValidateUpload::NO_READABLE_ROWS`, the first two copy strings.

- [ ] **Step 1: Write the failing service tests**

```ruby
test "a file where no row has a Goodreads book id is refused, and says so" do
  csv = goodreads_csv({"Title" => "Emma", "Author" => "Jane Austen", "Exclusive Shelf" => "read"},
    {"Book Id" => "n/a", "Title" => "Dune", "Author" => "Frank Herbert", "Exclusive Shelf" => "read"})
  result = ValidateUpload.call(user: @user, upload: upload(csv))

  assert_not result.success?
  assert_equal [ValidateUpload::NO_BOOK_IDS], result.errors
end

test "a file whose rows are unusable for other reasons is refused with the general message" do
  mixed = goodreads_csv({"Title" => "Emma", "Author" => "Jane Austen"}) + "656,War and Peace\n"
  no_titles = goodreads_csv({"Book Id" => "656", "Author" => "Leo Tolstoy"})

  [mixed, no_titles].each do |csv|
    result = ValidateUpload.call(user: @user, upload: upload(csv))

    assert_not result.success?
    assert_equal [ValidateUpload::NO_READABLE_ROWS], result.errors
  end
end

test "one usable row is enough" do
  csv = goodreads_csv({"Title" => "Emma", "Author" => "Jane Austen"},
    {"Book Id" => "656", "Title" => "War and Peace", "Author" => "Leo Tolstoy"})

  assert ValidateUpload.call(user: @user, upload: upload(csv)).success?
end
```

- [ ] **Step 2: Write the failing controller test**, next to "a refused upload re-renders the page as unprocessable". Post an uploaded CSV whose one row has a title and author and no Book Id, as the "create starts an import" test builds its upload. Assert `::Books::GoodreadsImport.count` does not change, the response is `:unprocessable_entity`, and `view_assigns["errors"]` is not empty.

- [ ] **Step 3: Run both files; the two refusal tests and the controller test fail**

Run: `mise exec -- bin/rails test test/lib/services/books/goodreads_imports/validate_upload_test.rb test/controllers/books/my/goodreads_imports_controller_test.rb`

- [ ] **Step 4: Implement.** Add the constants. In `ValidateUpload#call`, right after the "no books in it" refusal: when no row is valid, refuse with `NO_BOOK_IDS` if every row's `errors` includes `ExportRow::NO_BOOK_ID`, otherwise with `NO_READABLE_ROWS`. Add "no usable row" to the class comment's list.

- [ ] **Step 5: Add the doc bullet** after "anything that is not a Goodreads export with rows": `- a file in which no row is usable, such as one converted from another app with an empty Book Id column;`

- [ ] **Step 6: Run the two files again (all pass), then commit** as `Goodreads upload: refuse a file with no usable row`

### Task 2: Name the missing Book Id on the import page

**Files:**
- Modify: `web-app/app/lib/services/books/goodreads_imports/import_summary.rb` (`missing`, `reason`)
- Test: `web-app/test/lib/services/books/goodreads_imports/import_summary_test.rb`

**Interfaces:**
- Consumes: `Books::Goodreads::ExportRow::NO_BOOK_ID`
- Produces: `ImportSummary::NO_BOOK_ID = "This row has no Goodreads Book Id"`

- [ ] **Step 1: Write the failing test**

```ruby
test "a row that only lacks its Goodreads id says so; a blank one is still damaged" do
  {11 => {"Title" => "Emma", "Author" => "Jane Austen"}, 12 => {}}.each do |number, fields|
    parsed = ::Books::Goodreads::ExportRow.new(row_number: number, fields: fields)
    @import.rows.create!(row_number: number, outcome: :failed, raw: fields, error: parsed.errors.join("; "))
  end

  assert_equal ["This row has no Goodreads Book Id", "This row in the file was blank or damaged"],
    summary.missing.last(2).map(&:reason)
end
```

- [ ] **Step 2: Run it; it fails** with "blank or damaged" for the first row

Run: `mise exec -- bin/rails test test/lib/services/books/goodreads_imports/import_summary_test.rb`

- [ ] **Step 3: Implement.** Pluck `:error` in `missing` and pass it to `reason(outcome, edition_id, error)`. A row that would be `UNREADABLE` gets `NO_BOOK_ID` when its error equals `ExportRow::NO_BOOK_ID` exactly; a row with several faults has them joined with "; " and stays `UNREADABLE`.

- [ ] **Step 4: Run it again (all pass), then the whole suite and lint**

Run: `mise exec -- bin/rails test` and `mise exec -- bundle exec standardrb`
Expected: 0 failures, 0 errors, no new warnings, no offenses

- [ ] **Step 5: Commit** as `Goodreads import page: say when a row has no Book Id`
