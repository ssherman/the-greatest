# Permanent Identifier Removal Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An admin (or Codex through the admin MCP) can remove a wrong identifier from a book or any of its editions, and no automated writer ever puts it back on that book.

**Architecture:** A `Books::IdentifierRejection` row records "this value is not this book's" under a normalised key (family + value), scoped to the book and all its editions. Every book/edition identifier writer filters rejected values through one service and carries on. An `Identifier` validation is a backstop that makes a forgetful writer fail. The admin API gains remove-from-edition, list and restore. The book merger moves rejections and drops any a merge contradicts.

**Tech Stack:** Rails 8, Minitest + fixtures + Mocha, Sidekiq, the OpenAPI-generated admin MCP (`app/lib/mcp/catalog.rb`).

**Spec:** `docs/superpowers/specs/2026-11-29-permanent-identifier-removal-design.md`

## Global Constraints

- All Rails commands run from `web-app/`. Use generators (`bin/rails generate model`, `bin/rails generate sidekiq:job`), never hand-created models/jobs.
- `bin/rails db:migrate` runs annotaterb; commit the annotation with the migration. Never set `ANNOTATERB_SKIP_ON_DB_TASKS`. Delete annotation lines only for columns this branch's `schema.rb` lacks.
- Services live in `app/lib/services/books/identifier_rejections/` under `Services::Books::IdentifierRejections`, returning `Result = Struct.new(:success?, :data, :errors, keyword_init: true)`.
- Rails 8 enum syntax: `enum :family, {...}`.
- Minitest 6: `assert_nil`, never `assert_equal nil`. Check real fixture names (`books_books(:war_and_peace)`, `books_books(:crime_and_punishment)`, `books_editions(:wp_maude)`, `books_editions(:wp_volume_one)`).
- Real, checksum-valid ISBNs in tests: `9780544273443` / `0544273443` (Tolkien deluxe) and `9780062662637` / `0062662635` (The Dragon Republic).
- A rejected value never aborts a run: writers skip it and log `event=identifier_rejected_skip book_id=… identifier_type=… value=…` (or count it where the writer already reports counts).
- Before claiming done: `bin/rails test`, `bundle exec standardrb`, `CI=1 bin/rails zeitwerk:check`. No new warning lines. No UI, so no Playwright test.
- Never commit to `main`; this branch is `worktree-permanent-identifier-removal`.

## Review Focus

1. **Junk legacy values.** A legacy ISBN row with a bad checksum or a lowercase `x` must still be removable and its rejection must still block that exact value. `Key` must not return nil or raise for these. Test in Task 1.
2. **979-prefixed ISBN-13 and non-ISBN EAN-13.** A 979 ISBN has no ISBN-10 form. A 13-digit EAN that is not a valid ISBN is its own family. Neither may crash `Key`, and a 979 rejection must still block its EAN-13 twin. Test in Task 1.
3. **One product, one rejected ISBN.** On the 8944 shape, the remaining Amazon identifiers must still be written to the book and the edition. Test in Task 4.
4. **Restore after the edition moved or vanished.** Restore must skip (and report) a removed row whose edition no longer exists or now belongs to another book, and must not raise. Test in Task 3.
5. **Merge where one book's rejection meets the other book's value, including an edition-held value.** The merge must not fail on the backstop, and the rejection must be dropped and reported. Test in Task 7.

---

### Task 1: Rejection model, key normalisation, check service and backstop

**Files:**
- Create (generator): `app/models/books/identifier_rejection.rb`, migration, `test/models/books/identifier_rejection_test.rb`, fixture file `test/fixtures/books/identifier_rejections.yml` (leave it empty, with a comment)
- Create: `app/lib/services/books/identifier_rejections/key.rb`, `app/lib/services/books/identifier_rejections/check.rb`
- Modify: `app/models/identifier.rb` (backstop validation), `app/models/books/book.rb` (`has_many :identifier_rejections, class_name: "Books::IdentifierRejection", dependent: :destroy`)
- Test: `test/lib/services/books/identifier_rejections/key_test.rb`, `check_test.rb`, `test/models/identifier_test.rb`

**Interfaces:**
- Produces:
  - `Books::IdentifierRejection`: columns `book_id` (FK books_books, not null), `family` (integer enum, not null), `value` (string, not null), `note` (text, not null), `rejected_by_id` (FK `users`, not null), `removed_rows` (jsonb, not null, default `[]`), timestamps. Unique index `(book_id, family, value)`. `belongs_to :book, class_name: "Books::Book"`, `belongs_to :rejected_by, class_name: "User"`.
  - `enum :family, {isbn: 0, asin: 1, ean13: 2, goodreads: 3, openlibrary_work: 4, openlibrary_edition: 5, oclc: 6, wikidata: 7, librarything: 8, google: 9, bookshop: 10}`
  - `removed_rows` element shape (string keys): `{"holder_type" => "Books::Book"|"Books::Edition", "holder_id" => Integer, "identifier_type" => String, "value" => String, "source" => String|nil}`
  - `Key.call(identifier_type, value) -> [family_string, normalised_value] | nil` (nil only for non-book/edition types, e.g. `books_author_viaf`)
  - `Key.equivalent_pairs(identifier_type, value) -> [[identifier_type_string, value], ...]`: every book- and edition-level `[type, value]` a rejection of this key covers (used by Task 2 to find rows to delete)
  - `Check.new(book)`, `#rejected?(identifier_type, value) -> Boolean`, `#partition(pairs) -> [kept_pairs, rejected_pairs]` (pairs are `[type, value]`), `#rejection_for(identifier_type, value) -> Books::IdentifierRejection | nil`. Loads the book's rejections in one query on first use.
  - `Check.for(identifiable) -> Check | nil`: a `Books::Book` → its Check; a `Books::Edition` → its book's Check; anything else → nil.

- [ ] **Step 1: Generate the model**

Run: `bin/rails generate model Books::IdentifierRejection book:references family:integer value:string note:text rejected_by:references removed_rows:jsonb`
Then edit the migration: `null: false` on every column, `removed_rows` `default: []`, `foreign_key: {to_table: :users}` on `rejected_by`, and add `add_index :books_identifier_rejections, [:book_id, :family, :value], unique: true`. Run `bin/rails db:migrate` and `RAILS_ENV=test bin/rails db:migrate`. Check the annotation diff.

- [ ] **Step 2: Write the failing `Key` tests**

```ruby
test "every ISBN form of one publication shares a key" do
  key = ["isbn", "9780544273443"]
  assert_equal key, Key.call("books_work_isbn13", "9780544273443")
  assert_equal key, Key.call("books_edition_isbn10", "0544273443")
  assert_equal key, Key.call("books_edition_ean13", "9780544273443")
  assert_equal key, Key.call("books_edition_asin", "0544273443")
  assert_equal key, Key.call("books_work_isbn10", "054427344-3")
end
test "a B0 ASIN is its own family, upcased" do
  assert_equal ["asin", "B07SSCLDVF"], Key.call("books_work_asin", "b07sscldvf")
end
test "a 979 ISBN-13 keys as isbn and covers its EAN twin" do
  assert_equal ["isbn", "9791032305690"], Key.call("books_edition_ean13", "9791032305690")
end
test "an EAN-13 that is not an ISBN is family ean13" do
  assert_equal ["ean13", "4006381333931"], Key.call("books_edition_ean13", "4006381333931")
end
test "a bad-checksum ISBN still keys, on its cleaned value" do
  assert_equal ["isbn", "054427344X"], Key.call("books_work_isbn10", "054427344x")
end
test "work and edition types of one identity share a family" do
  assert_equal ["goodreads", "33"], Key.call("books_edition_goodreads_id", "33")
  assert_equal ["openlibrary_work", "OL27448W"], Key.call("books_work_openlibrary_duplicate_id", "OL27448W")
  assert_equal ["oclc", "12345"], Key.call("books_edition_oclc_number", "12345")
end
test "author types have no key" do
  assert_nil Key.call("books_author_viaf", "96987389")
end
test "equivalent_pairs lists every form for an ISBN" do
  pairs = Key.equivalent_pairs("books_edition_isbn10", "0544273443")
  assert_includes pairs, ["books_work_isbn13", "9780544273443"]
  assert_includes pairs, ["books_edition_ean13", "9780544273443"]
  assert_includes pairs, ["books_work_asin", "0544273443"]
  assert_includes pairs, ["books_edition_asin", "0544273443"]
end
```

(Use a checksum-valid 979 ISBN; verify `Books::Isbn.normalize("9791032305690")` is non-nil before using it, or pick another valid one.)

- [ ] **Step 3: Run them, expect NameError failures**

Run: `bin/rails test test/lib/services/books/identifier_rejections/key_test.rb`

- [ ] **Step 4: Implement `Key`**

Family by type: isbn13/isbn10 (work+edition) → isbn; ean13 → isbn if `Books::Isbn.normalize` gives an isbn13, else ean13; asin → isbn if it normalises as an ISBN-10, else asin (upcased); goodreads_id → goodreads; `books_work_openlibrary_id` and `books_work_openlibrary_duplicate_id` → openlibrary_work; `books_edition_openlibrary_id` → openlibrary_edition; `books_work_oclc_id`/`books_edition_oclc_number` → oclc; wikidata_qid → wikidata (upcased); librarything_id → librarything; google_id → google; bookshop_org_id → bookshop. An ISBN-typed value that fails `Books::Isbn.normalize` keys as isbn on `value.gsub(/[^0-9A-Za-z]/, "").upcase`. Other values are `strip`ped. `equivalent_pairs` returns, for an isbn key with a valid ISBN: work and edition isbn13, ean13, and (when an ISBN-10 exists) isbn10 and asin. For any other key: the work and edition types of that family with the value.

- [ ] **Step 5: Run Key tests, expect PASS**

- [ ] **Step 6: Write failing `Check` and backstop tests**

```ruby
# check_test.rb
setup do
  @book = books_books(:war_and_peace)
  Books::IdentifierRejection.create!(book: @book, family: :isbn, value: "9780544273443",
    note: "Tolkien's ISBN", rejected_by: users(<admin fixture>), removed_rows: [])
end
test "rejected? matches every form" do
  check = Check.new(@book)
  assert check.rejected?("books_edition_isbn10", "0544273443")
  assert check.rejected?("books_work_asin", "0544273443")
  refute check.rejected?("books_work_isbn13", "9780062662637")
end
test "partition keeps the good pairs" do
  kept, rejected = Check.new(@book).partition([["books_work_isbn10", "0544273443"], ["books_work_isbn10", "0062662635"]])
  assert_equal [["books_work_isbn10", "0062662635"]], kept
  assert_equal [["books_work_isbn10", "0544273443"]], rejected
end
test "for resolves an edition to its book" do
  assert Check.for(books_editions(:wp_maude)).rejected?("books_edition_isbn13", "9780544273443")
end
test "a rejection on one book does not touch another" do
  refute Check.new(books_books(:crime_and_punishment)).rejected?("books_work_isbn13", "9780544273443")
end

# identifier_test.rb (backstop)
test "creating a rejected value on a book's edition is invalid" do
  # rejection as above on war_and_peace
  row = Identifier.new(identifiable: books_editions(:wp_maude), identifier_type: :books_edition_isbn10, value: "0544273443", source: :amazon)
  refute row.valid?
  assert_includes row.errors[:value].join, "rejected"
end
test "moving an existing row onto a book that rejects it is invalid" do
  row = Identifier.create!(identifiable: books_books(:crime_and_punishment), identifier_type: :books_work_isbn13, value: "9780544273443", source: :legacy)
  row.identifiable_id = books_books(:war_and_peace).id
  refute row.valid?
end
test "updating only the source of a row is not checked" do
  # row already on war_and_peace created before the rejection; update!(source: :admin) succeeds
end
test "music identifiers are never checked"
```

Find the admin user fixture name in `test/fixtures/users.yml` first.

- [ ] **Step 7: Run, expect failures**

- [ ] **Step 8: Implement `Check` and the validation**

`Identifier`: `validate :not_rejected_for_book, if: :rejection_check_needed?`, where the check is needed when `identifiable_type` is `Books::Book` or `Books::Edition` and the record is new or `identifiable_id`, `identifiable_type` or `value` changed. Error on `:value`: `"#{value} was rejected for book #{book_id} (rejection #{id}); restore the rejection to add it back"`. Resolve the book via `Check.for(identifiable)`.

- [ ] **Step 9: Run the three test files plus `test/models/`, expect PASS**

- [ ] **Step 10: Commit**

```bash
git add -A app/models app/lib/services/books/identifier_rejections db test
git commit -m "feat(identifiers): rejection record, key normalisation and backstop"
```

---

### Task 2: Remove from the book or any edition, recording a rejection

**Files:**
- Create: `app/lib/services/books/identifier_rejections/reject.rb`
- Create (generator `bin/rails generate sidekiq:job books/identifier_rejection_buy_links`): `app/sidekiq/books/identifier_rejection_buy_links_job.rb` + test
- Modify: `app/controllers/api/v1/admin/books/identifiers_controller.rb` (`book_destroy`), `config/api/v1/admin_openapi.yaml` (`removeBookIdentifier`), `app/lib/services/books/buy_links/bookshop_check.rb` (`candidates`)
- Create: `app/lib/api/v1/admin/books/identifier_rejection_resource.rb`
- Test: `test/lib/services/books/identifier_rejections/reject_test.rb`, `test/controllers/api/v1/admin/books/identifiers_controller_test.rb`, `test/lib/services/books/buy_links/bookshop_check_test.rb`, the job test

**Interfaces:**
- Consumes: `Key.call`, `Key.equivalent_pairs`, `Check` (Task 1).
- Produces:
  - `Reject.call(book:, identifier:, note:, user:) -> Result` with `data: {rejection: Books::IdentifierRejection, removed: [Hash]}` (`removed` uses the `removed_rows` shape). The `identifier` must be held by the book or one of its editions, else `success?: false, data: {code: :not_found}`. One transaction: create (or reuse, appending to `removed_rows` and the note) the rejection, then destroy every row on the book and its editions matching `Key.equivalent_pairs`, snapshotting each into `removed_rows`. After commit, when any removed row was an ISBN, EAN or ASIN family, enqueue `Books::IdentifierRejectionBuyLinksJob.perform_async(book.id)`.
  - `IdentifierRejectionResource.new(rejection).to_h -> {id:, book_id:, family:, value:, note:, rejected_by: {id:, email:}, removed_rows: [...], created_at:}`
  - Endpoint: `DELETE /api/v1/admin/books/:id/identifiers/:identifier_id?note=…`. `note` is a required query param, 1 to 1,000 characters (missing or blank → 400). Response 200: `{data: <the named row as IdentifierResource>, removed: [<every removed row as IdentifierResource-shaped hash, with edition>], rejection: <IdentifierRejectionResource>}`. 404 when the row is neither the book's nor one of its editions'. Scope and policy unchanged (`books:admin:merge`, `BookPolicy#destroy?`). The author route keeps calling `AdminWrite.remove` unchanged.
  - Job `perform(book_id)`: `Services::Books::BuyLinks::Sync.call(book:)`. Then, if the book's `bookshop_org` BuyLink is neither hidden nor pinned and its `code` is now rejected (`Check#rejected?("books_edition_isbn13", code)`), set `code: nil, checked_at: nil` so the scheduled Bookshop check re-picks it.
  - `BookshopCheck#candidates` drops candidates whose isbn13 the book rejects (this covers `legacy_code` too).

- [ ] **Step 1: Write failing `Reject` tests**

```ruby
test "removing an edition-held ISBN removes every form on the book and its editions" do
  book = books_books(:war_and_peace)
  ed = Identifier.create!(identifiable: books_editions(:wp_maude), identifier_type: :books_edition_isbn10, value: "0544273443", source: :amazon)
  Identifier.create!(identifiable: books_editions(:wp_volume_one), identifier_type: :books_edition_ean13, value: "9780544273443", source: :legacy)
  Identifier.create!(identifiable: book, identifier_type: :books_work_isbn13, value: "9780544273443", source: :open_library)
  result = Reject.call(book: book, identifier: ed, note: "Tolkien deluxe ISBN", user: admin)
  assert result.success?
  assert_equal 3, result.data[:removed].size
  assert_equal ["isbn", "9780544273443"], [result.data[:rejection].family, result.data[:rejection].value]
  refute Identifier.where(value: %w[0544273443 9780544273443], identifiable_type: %w[Books::Book Books::Edition]).where(identifiable_id: [book.id, *book.edition_ids]).exists?
end
test "the same value on another book is untouched"
test "an identifier of another book is not_found and changes nothing"
test "a second removal of the same key reuses the rejection and appends removed_rows"
test "an ISBN removal enqueues the buy-link job; a Goodreads id removal does not"  # Sidekiq::Testing.fake!
```

- [ ] **Step 2: Run, expect failures. Step 3: implement `Reject`. Step 4: run, expect PASS.**

- [ ] **Step 5: Write failing controller tests**

```ruby
test "removing an edition's identifier returns the row, every removed row and the rejection" do
  # 200, assert_api_response_conform(status: 200, api: :admin); rows gone; rejection exists
end
test "a missing note is a 400"
test "an identifier on neither the book nor its editions is a 404"
test "a read token is refused"   # existing scope behaviour, keep
```

Use the merge-scoped token the existing remove tests use (`ApiTokenSecrets::ADMIN`; confirm in the file).

- [ ] **Step 6: Update the controller and OpenAPI**

In `book_destroy`, accept a row whose holder is the book or `Books::Edition` with `book_id == book.id`, read `note` with `text_param!(:note, required: true, max_length: 1_000)`, call `Reject`. OpenAPI `removeBookIdentifier`: add the `note` query parameter, a new `AdminIdentifierRejected` response schema (`data`, `removed`, `rejection`), and replace the `x-mcp` description with:

> Removes a wrong identifier from the book `id` for good. `identifier_id` is any row get_book_identifiers lists for this book, its own (`edition` null) or an edition's. Every form of the same value (ISBN-10, ISBN-13, EAN-13, and an ASIN equal to the ISBN-10) is removed from the book and all its editions, and a rejection is recorded so no import, enrichment or sync adds it back to this book. The same value on other books is untouched. `note` is required: the evidence that the value belongs to another work. Returns the named row, every removed row and the rejection. Undo with restore_book_identifier_rejection. A 404 means the row is neither this book's nor one of its editions'.

- [ ] **Step 7: Run the controller test and `test/lib/mcp/`, expect PASS**

- [ ] **Step 8: Job and Bookshop candidate tests, then implement**

```ruby
test "the job re-syncs and marks a Bookshop row holding a rejected ISBN due"
test "the job leaves a pinned or hidden Bookshop row alone"
test "Bookshop candidates skip a rejected ISBN, including legacy_code"
```

- [ ] **Step 9: Run those tests, expect PASS. Step 10: Commit.**

```bash
git commit -m "feat(admin-api): remove an identifier from a book or its editions for good"
```

---

### Task 3: List and restore rejections; refuse adding a rejected value

**Files:**
- Create: `app/lib/services/books/identifier_rejections/restore.rb`
- Create (generator `bin/rails generate controller api/v1/admin/books/identifier_rejections --skip-routes --no-helper --no-assets`, then shape it like `IdentifiersController`): `app/controllers/api/v1/admin/books/identifier_rejections_controller.rb`
- Modify: `config/routes.rb` (next to the identifiers routes, ~line 784-797), `config/api/v1/admin_openapi.yaml`, `app/lib/services/books/identifiers/admin_write.rb` (`add`)
- Test: `test/lib/services/books/identifier_rejections/restore_test.rb`, `test/controllers/api/v1/admin/books/identifier_rejections_controller_test.rb`, `test/lib/services/books/identifiers/admin_write_test.rb`, `test/controllers/api/v1/admin/books/identifiers_controller_test.rb`

**Interfaces:**
- Consumes: `Books::IdentifierRejection`, `IdentifierRejectionResource`, `Check`.
- Produces:
  - `Restore.call(rejection:) -> Result` with `data: {restored: [Identifier], skipped: [{row: Hash, reason: String}]}`. One transaction: destroy the rejection first, then recreate each `removed_rows` entry on its holder with its original type, value and source. Skip and report: holder missing (`"holder no longer exists"`); an edition whose `book_id` is no longer the rejection's book (`"edition now belongs to book N"`); a row already present (`"already present"`).
  - `GET /api/v1/admin/books/:id/identifier_rejections` (`books:admin:read`, paged with `render_page`, newest first): operationId `listBookIdentifierRejections`, tool `list_book_identifier_rejections`.
  - `DELETE /api/v1/admin/books/:id/identifier_rejections/:rejection_id` (`books:admin:write`, `BookPolicy#update?`): operationId `restoreBookIdentifierRejection`, tool `restore_book_identifier_rejection`. Response `{data: <rejection as it was>, restored: [...], skipped: [...]}`. 404 for a rejection not on this book.
  - `AdminWrite#add` on a `Books::Book`: when `Check.new(book).rejection_for(type, value)` exists, return `failure(:conflict, "#{value} was rejected for this book (rejection #{id}): restore it with restore_book_identifier_rejection")` → 422.

- [ ] **Step 1: Write failing `Restore` tests**

```ruby
test "restore puts every removed row back on its holder with its source"
test "restore skips and reports an edition that no longer exists"
test "restore skips and reports an edition that moved to another book"
test "restore skips a row that is already present"
test "after restore the value can be written again"   # Identifier.create! succeeds
```

- [ ] **Step 2: Run, fail. Step 3: implement. Step 4: run, pass.**

- [ ] **Step 5: Write failing controller and add-refusal tests**

```ruby
test "list returns the book's rejections, newest first"   # assert_api_response_conform
test "restore returns restored and skipped rows"
test "restoring another book's rejection is a 404"
test "adding a rejected value is a 422 naming the rejection"   # in identifiers_controller_test + admin_write_test
```

- [ ] **Step 6: Implement routes, controller, OpenAPI (both operations with `x-mcp` blocks; `restore` is `destructive: false`) and the `AdminWrite` refusal**

`list_book_identifier_rejections` x-mcp description: "Lists the identifiers removed from the book `id` for good, each with its family and value, the note giving the evidence, who removed it, when, and the rows removed. Book ids come from search_admin_books."
`restore_book_identifier_rejection` x-mcp description: "Undoes a removal: deletes the rejection and puts every removed row back on the book or edition that held it, with its original source. Rows whose edition is gone or now belongs to another book are skipped and listed. Use it only when the removal was a mistake."

- [ ] **Step 7: Run the controller tests and `test/lib/mcp/`, expect PASS. Step 8: Commit.**

```bash
git commit -m "feat(admin-api): list and restore identifier rejections"
```

---

### Task 4: Amazon and Goodreads writers respect rejections

**Files:**
- Modify: `app/lib/services/books/book_identifier_writer.rb`, `app/lib/services/books/amazon_edition_upserter.rb`, `app/lib/services/books/amazon_product_service.rb` (`persist_match`, ~line 151)
- Test: `test/lib/services/books/book_identifier_writer_test.rb`, `amazon_edition_upserter_test.rb`, `amazon_product_service_test.rb`

**Interfaces:**
- Consumes: `Check.new(book)#partition`, `#rejected?`.
- Produces: `BookIdentifierWriter::Result` gains `rejected: [[type, value], ...]`. Rejected pairs are dropped **before** `verified_conflicts`, so they can neither write nor raise a collision flag.

- [ ] **Step 1: Write failing tests**

```ruby
# book_identifier_writer_test.rb — the 8944 shape
test "a rejected pair is dropped and the rest still write, with no collision flag" do
  # book A rejects isbn 9780544273443; book B holds 0544273443 from worldcat
  # pairs: [["books_work_asin","0062662635"],["books_work_isbn10","0544273443"],["books_work_isbn10","0062662635"]]
  # assert written == the two good pairs; result.rejected == [["books_work_isbn10","0544273443"]]
  # assert_no_difference "DuplicateCandidate.count"
end
# amazon_edition_upserter_test.rb
test "a rejected ISBN in the product is not written to the edition; the others are"
# amazon_product_service_test.rb
test "a product whose own ASIN the book rejects is skipped: no edition, link or image"
```

- [ ] **Step 2: Run, fail. Step 3: implement.** In the upserter, skip rejected values in `write_identifiers` (log the skip). In `persist_match`, return before the upserter when `Check.new(book).rejected?("books_edition_asin", product["asin"])`, logging the skip.

- [ ] **Step 4: Run these files plus `test/lib/services/books/goodreads_enrichment/`, expect PASS. Step 5: Commit.**

```bash
git commit -m "feat(identifiers): Amazon and Goodreads writers skip rejected values"
```

---

### Task 5: Open Library, verification, Wikidata and replay writers respect rejections

**Files:**
- Modify: `app/lib/data_importers/books/book/providers/open_library.rb` (`stamp`, ~line 157, and the accepted work-key write near it), `app/lib/data_importers/books/book/providers/query_identifiers.rb`, `app/lib/services/books/verification/stamp.rb`, `app/lib/services/books/verification/apply_book.rb` (`set_work_key`, `save_duplicates`), `app/lib/services/books/verification/revert.rb` (`restore_work_keys`), `app/lib/services/books/verification/revert_second_chance.rb` (~line 87), `app/lib/services/books/alternate_titles/undo_findings.rb` (`recreate`), `app/lib/services/books/evidence/resolve_wikidata_work.rb` (`store`), `app/lib/services/books/goodreads_replay/apply/strip_identifier.rb` (`change`)
- Test: each file's existing test under `test/lib/...`

**Interfaces:**
- Consumes: `Check`.
- Produces, per writer:
  - OpenLibrary `stamp` and `QueryIdentifiers#populate`: skip rejected values (`QueryIdentifiers` leaves them out of `stamped`).
  - `Stamp.call` returns `:rejected` (new return value) and writes no finding when the book rejects `(type, value)`. Callers that `case` on the return value must treat `:rejected` like `:conflict` without a finding; grep the callers.
  - `ApplyBook#set_work_key`: when the key is rejected, return without destroying or creating anything. `save_duplicates`: skip rejected duplicates.
  - `Revert#restore_work_keys`, `RevertSecondChance`: skip a rejected old key (log it).
  - `UndoFindings.recreate`: return `"#{type} #{value} was rejected for this book"` (its existing refusal-string convention) instead of recreating.
  - `ResolveWikidataWork#store`: when the QID is rejected, keep the existing rows and return without storing.
  - `StripIdentifier.change`: skip a rejected add; it does not count as changed.

- [ ] **Step 1: Write one failing test per writer**, each named `"<writer> skips a value the book rejected"`, asserting the rejected row is absent and, where the writer writes several values, the others are present. For `Stamp`: `assert_equal :rejected, Stamp.call(...)` and no `VerificationFinding` created. For `set_work_key`: the book's existing work key is still there.

- [ ] **Step 2: Run, fail. Step 3: implement. Step 4: run each file plus `test/lib/services/books/verification/` and `test/lib/data_importers/books/`, expect PASS. Step 5: Commit.**

```bash
git commit -m "feat(identifiers): Open Library, verification, Wikidata and replay writers skip rejected values"
```

---

### Task 6: Legacy sync migrators and the edition backfill respect rejections

**Files:**
- Create: `app/lib/services/books/identifier_rejections/index.rb`
- Modify: `app/lib/services/books_migration/identifier_migrator.rb` (`upsert_identifier`), `app/lib/services/books/edition_identifier_backfill.rb`
- Test: `test/lib/services/books/identifier_rejections/index_test.rb`, `test/lib/services/books_migration/identifier_migrator_test.rb` (or the concrete migrator's test that exists), `test/lib/services/books/edition_identifier_backfill_test.rb`

**Interfaces:**
- Consumes: `Key`, `Books::IdentifierRejection`.
- Produces: `Index.load -> Index`, an in-memory snapshot of every rejection (the table is small) plus the edition ids of rejected books, built in two queries. `#rejected?(identifiable_type:, identifiable_id:, identifier_type:, value:) -> Boolean`. Bulk writers hold one `Index` per run (`@rejection_index ||= Index.load`) instead of querying per row.

- [ ] **Step 1: Write failing tests**

```ruby
test "Index answers for a book and for an edition of that book"
test "a sync redirect onto a book that rejects the value skips the row instead of raising"
test "the edition backfill leaves out a rejected value"
```

- [ ] **Step 2: Run, fail. Step 3: implement** (`upsert_identifier` returns nil when rejected, logging the skip; the backfill filters `rows` before `insert_all`). **Step 4: run, pass. Step 5: Commit.**

```bash
git commit -m "feat(identifiers): legacy sync and edition backfill skip rejected values"
```

---

### Task 7: Merges move rejections and drop the ones a merge contradicts

**Files:**
- Modify: `app/lib/books/book/merger.rb` (new `merge_identifier_rejections`, called first in `merge_all_associations`, before `merge_editions`), `app/lib/services/books/admin_merge.rb` (`warnings_for`)
- Test: `test/lib/books/book/merger_test.rb`, `test/lib/services/books/admin_merge_test.rb`

**Interfaces:**
- Consumes: `Key`, `Books::IdentifierRejection`.
- Produces: `merger.stats[:identifier_rejections_dropped] -> [{family:, value:, from_book_id:}]` and `stats[:identifier_rejections_moved] -> Integer`. `AdminMerge` adds warning `{code: "identifier_rejections_dropped", message: "…", rejections: [...]}` when the list is non-empty.

Algorithm: collect the keys (`Key.call`) of every identifier on both books and all their editions. Drop each rejection on either book whose key is in the **other** book's key set (it is contradicted by the merge) and record it. Move the source's remaining rejections to the target, skipping ones the target already has (destroy the source copy). Running first means the later `update!`s of identifiers and editions never meet a contradicted rejection.

- [ ] **Step 1: Write failing tests**

```ruby
test "the source's rejections move to the survivor"
test "a survivor rejection of a value the source's edition holds is dropped and reported, and the merge succeeds"
test "a source rejection of a value the survivor holds is dropped and reported"
test "AdminMerge reports identifier_rejections_dropped as a warning"
```

- [ ] **Step 2: Run, fail. Step 3: implement. Step 4: run `test/lib/books/book/` and `test/lib/services/books/admin_merge_test.rb`, plus the submission and Goodreads replay merge tests (`test/lib/services/books/book_submissions/`, `test/lib/services/books/goodreads_replay/`), expect PASS. Step 5: Commit.**

```bash
git commit -m "feat(identifiers): merges carry identifier rejections"
```

---

### Task 8: Prompt, usage guide, feature docs, full verification

**Files:**
- Modify: `config/mcp/books/prompts/duplicates.md.erb:26`, `config/mcp/books/admin_usage.md` (line 29's tool list and permanence sentence), `docs/features/identifier-provenance.md`, `docs/features/mcp-server.md` (where it lists the identifier tools)

- [ ] **Step 1: Replace the duplicates rule at line 26 with exactly:**

> - Identifiers: when independent evidence (a publisher page, a library catalogue, the ISBN agency) proves an identifier belongs to a different work, remove it with remove_book_identifier, whatever its source and whether the book or one of its editions holds it (rows from get_book_identifiers, `edition` null or not). Put the evidence in the `note`. The removal is permanent: no import or enrichment adds that value back to this book. When you cannot prove which work an identifier belongs to, leave it and say so in the pair's note. For authors, delete an identifier with remove_author_identifier only when its source is legacy and you have proved it belongs to a different person.

- [ ] **Step 2: Update `admin_usage.md`:** add `list_book_identifier_rejections` and `restore_book_identifier_rejection` to the identifier tools, and say `remove_book_identifier` now records a rejection that keeps the value off the book for good.

- [ ] **Step 3: Update the two feature docs** with a short "Rejected identifiers" section: what a rejection covers (book + editions, every form), which writers honour it, the backstop, merge behaviour, and restore. Dispatching the Technical Writer agent for this is fine.

- [ ] **Step 4: Full verification**

Run: `bin/rails test` → 0 failures, 0 errors, no new warning lines.
Run: `bundle exec standardrb` → no offenses.
Run: `CI=1 bin/rails zeitwerk:check` → "All is good!".
Run: `git grep -nE "identifiers\.(find_or_initialize_by|find_or_create_by|create|build|new)|Identifier\.(create|new|insert_all|upsert_all|find_or_)" -- app lib` and confirm every book/edition writer in the output is either covered by Tasks 4-6 or reaches the backstop only for values a rejection cannot cover (author, series, music, games writers are out of scope).

- [ ] **Step 5: Commit**

```bash
git commit -m "docs(identifiers): rejected identifiers in the duplicates rule, usage guide and feature docs"
```

## After merge (not code)

Codex re-works the dismissed pairs whose notes say "flagged" (8955, 8954, 8944, 8941, 8939, 8936, 8935, 8934, 8933, 8932 and earlier ones) with the new rule.
