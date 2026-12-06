# Book Cover Enrichment Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Put real covers on ranked books first and then on the books readers list most, never save junk
images as covers, and show small covers unstretched on the book page.

**Architecture:** One shared attach service (`Services::Books::Covers::Attach`) enforces the size floor and the
replacement rule for every automatic source. Amazon, the legacy sync and the Goodreads step call it; a paced
Sidekiq sweep tries edition covers and Goodreads page covers in priority order; a `books.cover` enrichment-queue
type hands agents what the sweep could not do; an admin API operation (and so an MCP tool) sets one cover by hand.

**Tech Stack:** Rails 8, Sidekiq 8 (+ sidekiq-cron), ActiveStorage on R2, ruby-vips, Down, Minitest 6 + Mocha,
ViewComponent, JSONSchemer.

**Spec:** `docs/superpowers/specs/2026-12-02-book-cover-enrichment-design.md` (approved by Shane 2026-12-05). Read
it before any task: section numbers below (§1-§10) are the spec's.

## Global Constraints

- Books only. Music and games keep `Services::Amazon::BaseProductService#attach_primary_image` unchanged.
- Size floor: refuse width < 80 or height < 80 (px), or height/width outside 0.5..3.0.
- Upgradeable cover: a primary image whose recorded width is < 200 and whose source is not protected.
- Protected sources: `admin`, `admin_mcp`. An image with no recorded width is never upgradeable.
- Download cap 10 MB (`10 * 1024 * 1024`, as `attach_primary_image`).
- Allowed types: `Image::ALLOWED_CONTENT_TYPES` (jpeg, png, webp, gif).
- Image provenance lives in `Image#metadata`: `"source"` and `"source_url"` (plus `"legacy_blob_key"` for legacy).
- Source names: `amazon`, `amazon_edition`, `edition`, `goodreads`, `legacy_migration`, `agent`, `admin`, `admin_mcp`.
- Ledger kind `books.cover`. Only the sweep (mode `sourced`, provider `sweep`), the agent queue (mode `agent`,
  provider `agent`) and the admin tool (mode `agent`, provider `admin_mcp`) write ledger rows.
- Sweep Goodreads fetches: default 1,000 a UTC day (`BOOKS_COVER_SWEEP_GOODREADS_DAILY`); sweep off unless
  `BOOKS_COVER_SWEEP_ENABLED` is `1`/`true`. Settings live in `Rails.application.config.x.book_covers`.
- Edition binding order everywhere: `hardcover paperback mass_market ebook other leather_bound library_binding audiobook`.
- Project rules (AGENTS.md): Rails generators (`bin/rails generate sidekiq:job books/foo`, `bin/rails generate
  view_component:component Books::Foo book`, `bin/rails generate migration ...`); services in `app/lib/services/`,
  jobs in `app/sidekiq/`; `bin/rails db:migrate` runs annotaterb, never set `ANNOTATERB_SKIP_ON_DB_TASKS`;
  `bundle exec standardrb`; Minitest 6 (`assert_nil`, never `assert_equal nil`); no new warnings in a test run;
  CI has no Redis (inject `Books::OpenLibrary::FakeRedis`, never touch `REDIS_POOL` in tests); development images
  do not download (never run a blob download against the dev database).
- Tests generate real image bytes with `Vips::Image.black(width, height).write_to_buffer(".jpg")` (or `".gif"`,
  `".png"`); libvips is installed locally and in CI. Stub every network call (`Down.download`, page fetcher).

## Review Focus

1. **A URL that answers with HTML or a non-image** (a redirect to a login page, a 403 page): `Attach` returns
   `refused` with reason `bad_type` and never hands the bytes to Vips. Test in Task 1.
2. **A Goodreads id identifier whose value is not an integer** (production holds some: a `value::bigint` cast
   failed there on 2026-12-03): the sweep treats the book as `no_goodreads_id` and never raises. Test in Task 8.
3. **The same image URL submitted twice** (an agent retry, a re-run of the Goodreads step): the second call is
   `nothing_to_apply`, not a second image. Test in Task 1.
4. **A book merged or deleted between enqueue and run** (scheduler batch, fetch job waiting on the gate): the job
   returns quietly and clears its in-flight mark. Test in Task 9.
5. **A download over 10 MB or one that times out**: `failed` with the error in `reason`, nothing attached, no
   raise out of `Attach`. Test in Task 1.

---

### Task 1: Cover rules, the attach service and the cover ledger (§1)

**Files:**
- Create: `app/lib/services/books/covers/rules.rb`, `app/lib/services/books/covers/dimensions.rb`,
  `app/lib/services/books/covers/attach.rb`, `app/lib/services/books/covers/ledger.rb`
- Test: `test/lib/services/books/covers/rules_test.rb`, `test/lib/services/books/covers/dimensions_test.rb`,
  `test/lib/services/books/covers/attach_test.rb`, `test/lib/services/books/covers/ledger_test.rb`

**Interfaces:**
- Produces:
  - `Services::Books::Covers::Rules` (module): constants `MIN_SIDE = 80`, `UPGRADE_BELOW = 200`,
    `RATIO = (0.5..3.0)`, `MAX_BYTES = 10 * 1024 * 1024`, `PROTECTED_SOURCES = %w[admin admin_mcp]`,
    `BINDING_ORDER = %w[hardcover paperback mass_market ebook other leather_bound library_binding audiobook]`;
    `Rules.acceptable?(width:, height:) -> Boolean`; `Rules.refusal_reason(width:, height:) -> "too_small" | "bad_shape" | nil`;
    `Rules.upgradeable?(image) -> Boolean` (nil image → false); `Rules.width_of(image) -> Integer | nil` (blob
    metadata `"width"`); `Rules.needs_cover_sql -> String`, a SQL condition on `books_books` true when the book has
    no usable cover (no primary image with an attached file, or one whose blob width is < 200 and whose
    `images.metadata ->> 'source'` is not protected; unknown width counts as usable).
  - `Services::Books::Covers::Dimensions.call(bytes) -> [width, height] | nil` (Vips header read via
    `Vips::Image.new_from_buffer`; nil when Vips cannot read it).
  - `Services::Books::Covers::Attach.call(target:, source:, url: nil, io: nil, content_type: nil, filename: nil,
    from_image: nil, metadata: {}, override: false) -> Result` where
    `Result = Struct.new(:success?, :data, :errors, keyword_init: true)` and `data` is
    `{outcome:, reason:, image:, width:, height:, url:, replaced_image_id:}`; `outcome` ∈
    `:applied, :nothing_to_apply, :refused, :failed`. `success?` is true for every outcome but `:failed`.
    Exactly one of `url`, `io` (with `content_type`, `filename`), `from_image` is given. `target` is a
    `Books::Book` or `Books::Edition`.
  - `Services::Books::Covers::Ledger.record(book:, mode:, provider:, outcome:, reason: nil, facts: {}, citations: [], error: nil) -> Enrichment`
    (kind `"books.cover"`).

- [ ] **Step 1: Write the failing tests**

`rules_test.rb`: `acceptable?` false for 60×40, 110×1, 100×500 (ratio 5.0), 79×120; true for 80×120, 300×450,
300×300; `refusal_reason` gives `"too_small"` for 60×40 and 110×1, `"bad_shape"` for 100×500, nil for 300×450.
`upgradeable?` true for a primary image whose blob metadata width is 120 and source `goodreads`; false for width
120 with source `admin` or `admin_mcp`, for width 200, for an image with no width, and for nil.
`needs_cover_sql`: `Books::Book.where(Rules.needs_cover_sql)` includes a book with no images, a book whose only
primary image has width 120 (source `amazon`), and excludes a book with width 300, with width 120 source `admin`,
and with a primary image whose blob has no width.

`dimensions_test.rb`: returns `[60, 40]` for `Vips::Image.black(60, 40).write_to_buffer(".gif")`, `[300, 450]` for
a jpeg, nil for `"<html>not an image</html>"`.

`attach_test.rb` (stub `Down.download` to return a `Tempfile` holding generated bytes with `content_type` and
`original_filename` set):
- `applies a 300x450 jpeg to a book with no cover` → outcome `:applied`, one primary image, blob metadata
  `"width" => 300, "height" => 450`, image metadata `"source" => "goodreads", "source_url" => url`.
- `refuses the 60x40 gif` → `:refused`, reason `"too_small"`, no image created.
- `refuses an html response` → `:refused`, reason `"bad_type"` (content type `text/html`), `Dimensions` never called.
- `keeps a big cover` → book with a 300px primary image; attaching 600px → `:nothing_to_apply`, original kept.
- `upgrades a small cover and destroys the old one` → book with a 120px primary (source `amazon`); attaching 300px
  → `:applied`, `replaced_image_id` is the old id, old image gone, one primary image.
- `does not upgrade with a narrower image` → 120px existing, 100px new → `:nothing_to_apply`.
- `never replaces a protected small cover` → 120px existing with source `admin` → `:nothing_to_apply`.
- `override replaces a big cover and keeps the old one as non-primary` → 300px existing, `override: true`,
  source `admin_mcp` → `:applied`, old image still exists with `primary: false`.
- `the same url twice is nothing_to_apply` → second call with the same `url` while the first image is primary.
- `a download error is failed, not raised` → `Down.download` raises `Down::TooLarge` → `:failed`, `success?`
  false, reason includes the error message; same for `Down::TimeoutError`.
- `io bytes are attached with extra metadata` → `io:` + `metadata: {"legacy_blob_key" => "k"}` → image metadata
  has `"source" => "legacy_migration", "legacy_blob_key" => "k"`.
- `from_image copies an edition cover onto the book` → edition with a 300px primary image → book gets a new
  image whose blob checksum equals the edition blob's, source `edition`.
- `an edition target works` → `target: edition` → edition gets the primary image.

`ledger_test.rb`: `record` creates an `Enrichment` with kind `books.cover`, the given mode, provider, outcome,
reason and facts on the book.

- [ ] **Step 2: Run them to verify they fail**

Run: `bin/rails test test/lib/services/books/covers/`
Expected: FAIL (uninitialized constant `Services::Books::Covers`).

- [ ] **Step 3: Implement `Rules`, `Dimensions`, `Ledger`, then `Attach`**

`Attach` order: obtain bytes and content type (download with `Down.download(url, max_size: Rules::MAX_BYTES)`,
or `io.read`, or `from_image.file.download`); refuse `bad_type` unless the content type is in
`Image::ALLOWED_CONTENT_TYPES`; read dimensions (nil → `refused`/`"bad_type"`); refuse by `Rules.refusal_reason`;
then under a transaction-scoped advisory lock — `pg_advisory_xact_lock(namespace, target.id)` with namespace
`0x626b696d` for `Books::Book` (the constant `Books::MigrateCoverImageJob::ADVISORY_LOCK_NAMESPACE`, so the legacy
job and Attach serialise) and `0x6265696d` ("beim") for `Books::Edition` — re-read the target's primary image and
decide: none → attach; same `"source_url"` → `nothing_to_apply`; `override` → attach, old stays non-primary (the
`Image` `after_save` demotes it); `Rules.upgradeable?(existing)` and new width > existing width → attach, then
destroy the old image; otherwise `nothing_to_apply`. Attach the blob with `metadata: {"width" => w, "height" => h,
"identified" => true, "analyzed" => true}` so no analysis job re-reads it. Rescue `Down::Error` and
`ActiveRecord`/ActiveStorage errors into `:failed`; close and unlink any tempfile in `ensure`.

- [ ] **Step 4: Run the tests to verify they pass**

Run: `bin/rails test test/lib/services/books/covers/`
Expected: PASS, no warnings.

- [ ] **Step 5: Lint and commit**

```bash
bundle exec standardrb app/lib/services/books/covers test/lib/services/books/covers
git add app/lib/services/books/covers test/lib/services/books/covers
git commit -m "Books covers: one attach service with a size floor and an upgrade rule"
```

---

### Task 2: Amazon, the legacy job and admin uploads go through the rules (§1, §3 fallback)

**Files:**
- Modify: `app/lib/services/books/amazon_product_service.rb` (`persist_match`, `attach_book_cover`)
- Modify: `app/sidekiq/books/migrate_cover_image_job.rb`
- Modify: `app/controllers/admin/images_controller.rb` (`create`, `update`, `set_primary`)
- Test: `test/lib/services/books/amazon_product_service_test.rb`, `test/sidekiq/books/migrate_cover_image_job_test.rb`,
  `test/controllers/admin/images_controller_test.rb` (find the existing file with `grep -rl "ImagesController" test/controllers`)

**Interfaces:**
- Consumes: `Attach.call`, `Rules::BINDING_ORDER` (Task 1).
- Produces: nothing new; `MigrateCoverImageJob::ADVISORY_LOCK_NAMESPACE` stays (Task 1 reads it).

- [ ] **Step 1: Write the failing tests**

Amazon (follow the file's existing stubbing of the Amazon client and match task):
- `the book cover goes through the floor`: the best physical edition's image URL downloads a 60×40 gif → the book
  has no primary image afterwards and the run still succeeds.
- `the book cover falls back to an ebook edition when no physical edition has one`: persisted editions are a
  paperback with no image URL and an ebook with one → the book's primary image has source `amazon` and the
  ebook's URL as `source_url`.
- `fallback follows the binding order`: ebook and audiobook both have images → the ebook's is used.
- `an edition cover is attached with source amazon_edition`.
- `a small existing book cover is upgraded by a bigger Amazon cover` (existing 120px, new 500px).

Legacy job:
- `refuses junk legacy bytes`: the R2 body is a 60×40 gif → no image.
- Keep the existing provenance test passing (`"source" => "legacy_migration"`, `"legacy_blob_key"`); the
  existing tests' `"fake-jpeg-bytes"` bodies become generated jpeg bytes.

Admin images controller:
- `create on a book stamps source admin`; `create on an edition stamps source admin`;
  `create on a music album does not stamp a source`; `set_primary on a book image stamps source admin`;
  `update with primary true on a book image stamps source admin`.

- [ ] **Step 2: Run them to verify they fail**

Run: `bin/rails test test/lib/services/books/amazon_product_service_test.rb test/sidekiq/books/migrate_cover_image_job_test.rb <admin images controller test>`
Expected: the new tests FAIL.

- [ ] **Step 3: Implement**

`Books::AmazonProductService`: private `attach_cover(target:, source:, url:)` calling `Attach` (append
`"Image download failed: ..."` to `@errors` on `:failed`, matching today's message); `persist_match` uses it with
the edition and `"amazon_edition"`; `attach_book_cover` keeps `best_physical { has image }` and, when that is nil,
takes the first `@persisted` entry with an image in `Rules::BINDING_ORDER` order (ties by `popularity`, nil last),
source `"amazon"`. `MigrateCoverImageJob#perform` keeps its early "already has a primary image" return and the R2
read, then calls `Attach.call(target: book, source: "legacy_migration", io: StringIO.new(bytes), content_type:,
filename:, metadata: {"legacy_blob_key" => key})`; the job's own transaction and lock move into Attach.
`Admin::ImagesController`: when the image's parent is a `Books::Book` or `Books::Edition` and the image ends up
primary (create with primary, update with primary, set_primary), merge `"source" => "admin"` into its metadata.

- [ ] **Step 4: Run the tests to verify they pass**

Same command. Expected: PASS. Then `bin/rails test test/lib/services/amazon test/lib/services/music test/lib/services/games`
(music and games untouched) → PASS.

- [ ] **Step 5: Lint and commit**

```bash
bundle exec standardrb app/lib/services/books/amazon_product_service.rb app/sidekiq/books/migrate_cover_image_job.rb app/controllers/admin/images_controller.rb
git commit -am "Books covers: Amazon, legacy and admin uploads use the cover rules; Amazon falls back to ebook covers"
```

---

### Task 3: One-offs: remove junk covers, promote unused edition covers (§2, §6 one-off)

**Files:**
- Create: `app/lib/services/books/covers/remove_junk.rb`, `app/lib/services/books/covers/edition_cover.rb`
- Create (generators): `bin/rails generate sidekiq:job books/covers/remove_junk`,
  `bin/rails generate sidekiq:job books/covers/promote_edition_covers`
- Create: `lib/tasks/books/covers.rake`
- Test: `test/lib/services/books/covers/remove_junk_test.rb`, `test/lib/services/books/covers/edition_cover_test.rb`,
  the two generated job tests

**Interfaces:**
- Consumes: `Rules`, `Attach` (Task 1).
- Produces:
  - `Services::Books::Covers::RemoveJunk.call(apply: false, limit: nil) -> Result` with
    `data: {by_size: {"60x40" => n, ...}, by_month: {"2026-11" => n, ...}, unknown_dimensions: n, destroyed: n}`;
    finds `Image` rows on `Books::Book` and `Books::Edition` whose blob has recorded width and height failing
    `Rules.acceptable?`; with `apply: true` destroys them in batches of 500.
  - `Services::Books::Covers::EditionCover.call(book:) -> Result` with
    `data: {outcome:, attempts: [{edition_id:, binding:, outcome:, reason:}], image:}`: tries the book's editions'
    primary images in `Rules::BINDING_ORDER` (within a binding, lowest `popularity` first, nil last) with
    `Attach(from_image:, source: "edition")`, stopping at the first `:applied` or `:nothing_to_apply`.
  - `Books::Covers::RemoveJunkJob#perform(limit = nil)` → `RemoveJunk.call(apply: true, limit:)`, logs the counts.
  - `Books::Covers::PromoteEditionCoversJob#perform(after_id = 0, batch = 500)` → books with
    `Rules.needs_cover_sql` and at least one edition image, `id > after_id`, ordered by id, `EditionCover` each,
    then re-enqueues itself with the last id until none are left. Writes no ledger row.
  - Rake: `books:covers:remove_junk[dry_run|apply]` (dry_run prints `RemoveJunk.call` counts; apply enqueues the
    job), `books:covers:promote_edition_covers[dry_run|apply]` (dry_run prints how many books qualify).

- [ ] **Step 1: Write the failing tests**

`remove_junk_test.rb`: with a book whose primary is 60×40, an edition image 110×1, a book cover 300×450 and an
image with no recorded width: dry run counts `{"60x40" => 1, "110x1" => 1}`, `unknown_dimensions` 1, destroys
nothing; `apply: true` destroys exactly the two and leaves the others; `limit: 1` destroys one.
`edition_cover_test.rb`: book with no cover, a paperback edition with a 300px image and an ebook with a 400px
image → paperback's image is copied (`attempts.first[:binding] == "paperback"`); book whose only edition image is
60×40 → outcome `:refused`, attempts lists it; book with a 300px cover already → `:nothing_to_apply`.
Job tests: `RemoveJunkJob` calls `RemoveJunk` with `apply: true`; `PromoteEditionCoversJob` covers two qualifying
books and enqueues the next batch only when the batch was full (`Sidekiq::Testing.fake!` block).

- [ ] **Step 2: Run them to verify they fail**

Run: `bin/rails test test/lib/services/books/covers/remove_junk_test.rb test/lib/services/books/covers/edition_cover_test.rb test/sidekiq/books/covers`
Expected: FAIL.

- [ ] **Step 3: Implement the two services, the two jobs (queue `low`), and the rake tasks**

Read dimensions in SQL: `(active_storage_blobs.metadata::jsonb ->> 'width')::int` and `'height'`.

- [ ] **Step 4: Run the tests to verify they pass**

Same command. Expected: PASS.

- [ ] **Step 5: Add the launch steps and commit**

Append two steps to `docs/launch-todo.md` section 4 (after the last numbered step; check the current last number):
"Covers: remove the junk images" (after this PR deploys: `bin/rails "books:covers:remove_junk[dry_run]"`, expect
~311 at 60x40 and ~15 at 110x1, then `[apply]`) and "Covers: promote unused edition covers" (`[dry_run]`, expect
~192 ranked among them, then `[apply]`). Each says "Shane runs with `!`" like its neighbours.

```bash
bundle exec standardrb app/lib/services/books/covers app/sidekiq/books/covers lib/tasks/books/covers.rake test/lib/services/books/covers test/sidekiq/books/covers
git add -A app/lib/services/books/covers app/sidekiq/books/covers lib/tasks/books/covers.rake test ../docs/launch-todo.md
git commit -m "Books covers: remove junk covers and promote unused edition covers"
```

---

### Task 4: The book page shows a small cover at its own size (§9)

**Files:**
- Create (generator): `bin/rails generate view_component:component Books::Cover book`
  → `app/components/books/cover_component.rb`, `.html.erb`, `test/components/books/cover_component_test.rb`
- Modify: `app/views/books/books/show.html.erb` (the `<figure>` contents in `book-sidebar-card`)

**Interfaces:**
- Consumes: `Rules.width_of`, `Rules::UPGRADE_BELOW` (Task 1).
- Produces: `Books::CoverComponent.new(book:)`; public `display_mode -> :full | :framed | :placeholder` and
  `width -> Integer | nil`.

- [ ] **Step 1: Write the failing test**

`display_mode` is `:placeholder` with no primary image, `:full` for width 300, `:full` for an image with no
recorded width, `:framed` for width 120 and for width 199, `:full` for width 200. One render test per mode that
the cover `img` (alt "Cover of <title>") is present for `:full`/`:framed` and absent for `:placeholder`.

- [ ] **Step 2: Run it to verify it fails**

Run: `bin/rails test test/components/books/cover_component_test.rb`
Expected: FAIL.

- [ ] **Step 3: Implement and move the markup**

`:full` is today's `image_tag` markup unchanged; `:placeholder` is today's placeholder block unchanged; `:framed`
is the placeholder's box (`w-full max-w-[180px] sm:max-w-[240px] lg:max-w-none mx-auto aspect-[2/3] bg-base-300
rounded-lg flex items-center justify-center`) holding the same `image_tag` with an inline `max-width: <width>px`
and `h-auto rounded shadow-md`, never stretched. The show page renders `Books::CoverComponent.new(book: @book)`
inside the existing `<figure>`.

- [ ] **Step 4: Run the tests to verify they pass**

Run: `bin/rails test test/components/books/cover_component_test.rb test/controllers/books`
Expected: PASS.

- [ ] **Step 5: Lint and commit**

```bash
bundle exec standardrb app/components/books/cover_component.rb test/components/books/cover_component_test.rb
git add app/components/books/cover_component* test/components/books/cover_component_test.rb app/views/books/books/show.html.erb
git commit -m "Book page: show a small cover at its own size in the placeholder's frame"
```

---

### Task 5: User-list counts, and the Amazon refresh visits the most-listed books first (§5, §3 order)

**Files:**
- Create (generator): `bin/rails generate migration AddUserListUsersCountToBooksBooks`
- Create: `app/lib/services/books/user_list_counts.rb`
- Create (generator): `bin/rails generate sidekiq:job books/user_list_counts`
- Modify: `config/schedule.yml`, `app/lib/books/amazon_refresh_due_query.rb` (`unranked_due`)
- Test: `test/lib/services/books/user_list_counts_test.rb`, `test/sidekiq/books/user_list_counts_job_test.rb`,
  `test/lib/books/amazon_refresh_due_query_test.rb`

**Interfaces:**
- Produces: column `books_books.user_list_users_count integer, null: false, default: 0` with an index;
  `Services::Books::UserListCounts.call -> Result` (`data: {updated: n}`); `Books::UserListCountsJob#perform`;
  cron entry `books_user_list_counts` at `"45 3 * * *"`.

- [ ] **Step 1: Write the migration and migrate**

`add_column :books_books, :user_list_users_count, :integer, null: false, default: 0` and
`add_index :books_books, :user_list_users_count`. Run `bin/rails db:migrate` (annotaterb runs with it; keep only
annotation lines for this branch's columns).

- [ ] **Step 2: Write the failing tests**

`user_list_counts_test.rb`: a book on two users' lists (one user has it on two lists) → 2; a book removed from its
only list → back to 0 on the next call; a `Music::Album` user-list item never touches a book; a second call with
nothing changed reports `updated: 0`.
`amazon_refresh_due_query_test.rb`: with no ranked books due, unranked due books come back ordered by
`user_list_users_count` descending, then id; ranked due books still come first.

- [ ] **Step 3: Run them to verify they fail**

Run: `bin/rails test test/lib/services/books/user_list_counts_test.rb test/lib/books/amazon_refresh_due_query_test.rb`
Expected: FAIL.

- [ ] **Step 4: Implement**

`UserListCounts`: two set-based `UPDATE`s — set the distinct-user count from `user_list_items` joined to
`user_lists` (`listable_type = 'Books::Book'`) where it differs (`IS DISTINCT FROM`), and set 0 where a book with a
non-zero count no longer appears. The job calls it on queue `low`. `unranked_due` orders by
`books_books.user_list_users_count DESC, books_books.id ASC`.

- [ ] **Step 5: Run the tests to verify they pass, lint, commit**

Run the same tests plus `test/sidekiq/books/user_list_counts_job_test.rb test/sidekiq/books/amazon_refresh_scheduler_job_test.rb`. Expected: PASS.

```bash
bundle exec standardrb app/lib/services/books/user_list_counts.rb app/sidekiq/books/user_list_counts_job.rb app/lib/books/amazon_refresh_due_query.rb
git add -A db app/models/books/book.rb app/lib app/sidekiq config/schedule.yml test
git commit -m "Books: daily user-list counts; the Amazon refresh takes the most-listed unranked books first"
```

---

### Task 6: Goodreads pages keep their cover URL (§4, parser and storage)

**Files:**
- Modify: `app/lib/books/goodreads/book_page.rb` (`VERSION` 2 → 3, `Facts` gains `:cover_url`)
- Create (generator): `bin/rails generate migration AddCoverUrlToBooksGoodreadsPages cover_url:string`
- Modify: `app/lib/services/books/goodreads_pages/fetch_page.rb` (`enrichment`), `app/lib/services/books/goodreads_pages/reparse.rb`
- Create (generator): `bin/rails generate sidekiq:job books/covers/reparse_goodreads_pages`; add rake
  `books:covers:reparse_goodreads_pages` to `lib/tasks/books/covers.rake`
- Test: `test/lib/books/goodreads/book_page_test.rb`, `test/lib/services/books/goodreads_pages/fetch_page_test.rb`,
  `test/lib/services/books/goodreads_pages/reparse_test.rb`, the job test

**Interfaces:**
- Produces: `Books::Goodreads::BookPage::Facts#cover_url -> String | nil`; column `books_goodreads_pages.cover_url`;
  `Books::Covers::ReparseGoodreadsPagesJob#perform(after_id = 0, batch = 500)` (found, fetched pages with HTML
  and `parser_version < BookPage::VERSION`, by id, `Reparse` each, re-enqueue while a full batch was read).

- [ ] **Step 1: Write the failing tests**

`book_page_test.rb` using the gzipped fixtures in `test/fixtures/files/goodreads/pages/`: `war_and_peace_656`
→ `cover_url` `"https://m.media-amazon.com/images/S/compressed.photo.goodreads.com/books/1413215930i/656.jpg"`;
`no_next_data_129650` (markup path) → `".../1333577773i/129650.jpg"`; a page whose `og:image` is
`https://s.gr-assets.com/assets/nophoto/book/111x148-bcc042a9c91a29c1d680899eff700a03.png` → nil (inline HTML);
`not_found_99999999999` is not found, no facts.
`fetch_page_test.rb`: a stored found page has `cover_url`; a refresh of a legacy row fills it; the existing
`assert_equal 2, page.parser_version` becomes `assert_equal ::Books::Goodreads::BookPage::VERSION, page.parser_version`.
`reparse_test.rb`: a version-2 page with HTML gains `cover_url` and version 3.
Job test: reparses two version-2 pages; leaves a legacy page without HTML alone.

- [ ] **Step 2: Migrate, then run the tests to verify they fail**

Run: `bin/rails db:migrate` then `bin/rails test test/lib/books/goodreads/book_page_test.rb test/lib/services/books/goodreads_pages`
Expected: the new tests FAIL.

- [ ] **Step 3: Implement**

`BookPage#cover_url` reads `meta[property="og:image"]` and keeps it only when the host is `m.media-amazon.com`,
`images-na.ssl-images-amazon.com` or `i.gr-assets.com` and the path contains `/books/` and not `nophoto`. Both
`from_next_data` and `from_markup` pass it. `FetchPage#enrichment` and `Reparse#call`'s update include
`cover_url`. The job runs on queue `low`.

- [ ] **Step 4: Run all Goodreads tests**

Run: `bin/rails test test/lib/books/goodreads test/lib/services/books/goodreads_pages test/lib/services/books/goodreads_enrichment test/lib/workflows`
Expected: PASS (the version bump must not break the Goodreads step's `held_page`).

- [ ] **Step 5: Launch step, lint, commit**

Add a `docs/launch-todo.md` section 4 step "Covers: read the cover from stored Goodreads pages"
(`bin/rails books:covers:reparse_goodreads_pages`, after this deploys, before the sweep is turned on).

```bash
bundle exec standardrb app/lib/books/goodreads app/lib/services/books/goodreads_pages app/sidekiq/books/covers lib/tasks/books/covers.rake
git add -A db app/models/books/goodreads_page.rb app/lib app/sidekiq lib/tasks test ../docs/launch-todo.md
git commit -m "Goodreads pages keep their cover URL; reparse job for stored pages"
```

---

### Task 7: The Goodreads step attaches the cover of the page it applied (§4)

**Files:**
- Modify: `app/lib/workflows/books/steps/goodreads.rb` (`apply`)
- Test: `test/lib/workflows/books/steps/goodreads_test.rb` (find with `grep -rl "Steps::Goodreads" test`)

**Interfaces:**
- Consumes: `Attach.call` (Task 1), `GoodreadsPage#cover_url` (Task 6).

- [ ] **Step 1: Write the failing tests**

`a matched page with a cover_url attaches it as the book's cover, source goodreads`; `a matched page without a
cover_url attaches nothing`; `a refused cover does not fail the step` (outcome still `matched`).

- [ ] **Step 2: Run to verify they fail**

Run: `bin/rails test <goodreads step test>`
Expected: FAIL.

- [ ] **Step 3: Implement**

In `apply(page)`, after `GoodreadsEnrichment::Apply.call` (outside its transaction): when `page.cover_url` is
present, `Attach.call(target: @book, source: "goodreads", url: page.cover_url)`; log a `:failed` result, never
raise.

- [ ] **Step 4: Run to verify they pass, lint, commit**

```bash
bin/rails test <goodreads step test>
bundle exec standardrb app/lib/workflows/books/steps/goodreads.rb
git commit -am "Goodreads step: attach the matched page's cover"
```

---

### Task 8: The sweep, one book at a time (§6)

**Files:**
- Create: `app/lib/services/books/covers/sweep/candidates.rb`, `app/lib/services/books/covers/sweep/in_flight.rb`,
  `app/lib/services/books/covers/sweep/run_book.rb`, `app/lib/services/books/covers/sweep/fetch_budget.rb`
- Create: `config/initializers/book_covers.rb`
- Test: `test/lib/services/books/covers/sweep/{candidates,in_flight,run_book,fetch_budget}_test.rb`

**Interfaces:**
- Consumes: `Rules`, `Attach`, `Ledger`, `EditionCover` (Tasks 1, 3); `GoodreadsPage#cover_url` (Task 6);
  `Services::Books::GoodreadsEnrichment::PageCheck.call(book:, page:) -> Verdict(ok, reason)` (existing).
- Produces:
  - `Rails.application.config.x.book_covers`: `sweep_enabled` (ENV `BOOKS_COVER_SWEEP_ENABLED`),
    `sweep_batch_size` 50, `sweep_low_water` 10, `sweep_daily_goodreads_fetches` (ENV
    `BOOKS_COVER_SWEEP_GOODREADS_DAILY`, default 1000), `sweep_min_user_list_users` 1, `in_flight_ttl` 1 day.
  - `Services::Books::Covers::Sweep::Candidates.ids(limit:, exclude: []) -> [Integer]` in sweep order;
    `Candidates.eligible?(book) -> Boolean` (same conditions for one book).
  - `Services::Books::Covers::Sweep::InFlight.new(redis: nil)` with `add(ids)`, `ids -> [Integer]`,
    `remove(id)`, `touch(id)`; a Redis hash `covers:sweep:in_flight` of book id → expiry epoch, expired fields
    dropped on read. Uses only `hset/hgetall/hdel` (extend `Books::OpenLibrary::FakeRedis` with `hset`/`hdel` if
    it lacks them).
  - `Services::Books::Covers::Sweep::FetchBudget.new(redis: nil)` with `spent? -> Boolean`, `take! -> Integer`,
    `remaining -> Integer`; Redis hash `covers:sweep:goodreads:<UTC yyyy-mm-dd>` field `count` via `hincrby`,
    expiring after two days.
  - `Services::Books::Covers::Sweep::RunBook.call(book:, fetched: false) -> Result` with
    `data: {status: :done | :needs_fetch, goodreads_book_id: Integer | nil, enrichment: Enrichment | nil}`.

- [ ] **Step 1: Write the failing tests**

`candidates_test.rb`:
- a ranked book with no cover and `amazon_enriched_at` set is a candidate; one with `amazon_enriched_at` nil is not;
  a book with a 300px cover is not; one with a 120px cover (source `amazon`) is; a provisional or untitled book is not.
- order: ranked by rank first, then unranked by `user_list_users_count` desc then id; unranked with count 0 left
  out (min 1); `exclude:` drops ids.
- a book with a sweep row (`books.cover`, provider `sweep`) is not a candidate; it is again when an edition image,
  its Goodreads page row (`updated_at`) or its `books_work_goodreads_id` identifier is newer than that row; a
  ledger row from provider `agent` does not count as a sweep row.
- `eligible?` agrees with `ids` for each of the above.

`run_book_test.rb` (stub `Attach`/`Down` with generated bytes; `PageCheck` real, books built to pass or fail it):
- an edition cover is used first → `status: :done`, sweep row `applied`, facts `attempts` lists it.
- no edition cover, Goodreads page row found with `cover_url`, page check passes → cover attached with source
  `goodreads`; sweep row `applied`.
- page check fails on the title only → nothing attached; sweep row `nothing_to_apply`, reason `"title_lead"`,
  facts `"lead" => {"goodreads_book_id", "page_title", "cover_url"}`.
- page check fails on the author → reason `"page_check_failed"`, no lead.
- no Goodreads id identifier → reason `"no_goodreads_id"`; an identifier value `"abc"` → same, no raise
  (Review Focus 2).
- a legacy page row (no HTML) or no page row, `fetched: false` → `status: :needs_fetch` with the id, no row
  written; the same with `fetched: true` and still no `cover_url` → reason `"goodreads_no_cover"`.
- every Goodreads cover refused by the floor → reason `"all_refused"`.

`in_flight_test.rb` and `fetch_budget_test.rb` against `Books::OpenLibrary::FakeRedis`: add/ids/remove, expiry
with `travel`; `take!` counts, `spent?` at the configured cap, the count resets on the next UTC day.

- [ ] **Step 2: Run them to verify they fail**

Run: `bin/rails test test/lib/services/books/covers/sweep`
Expected: FAIL.

- [ ] **Step 3: Implement**

`Candidates`: start from titled, non-provisional books with `Rules.needs_cover_sql` and `amazon_enriched_at IS NOT
NULL`, `LEFT JOIN` the default primary ranking (`Services::Books::QueueTypes::BookScope#ranked_join_sql` gives the
join), keep ranked books and unranked ones with `user_list_users_count >= sweep_min_user_list_users`; the
eligibility condition compares `max(enrichments.created_at)` for `kind = 'books.cover' AND provider = 'sweep'` with
the newest edition image `created_at`, the page row's `updated_at` (joined on the identifier value only when it is
all digits: `value ~ '^[0-9]+$'`) and the identifier's `created_at`; order `COALESCE(rank, 1000000000), -count, id`.
`RunBook` order: `EditionCover`; then the book's Goodreads id (first `books_work_goodreads_id` whose value is all
digits); the page row; if it has no `cover_url` and is legacy or missing and `fetched` is false → `:needs_fetch`;
otherwise `PageCheck`, then `Attach(url: page.cover_url, source: "goodreads")`. Exactly one `Ledger.record(mode:
:sourced, provider: "sweep", ...)` per finished book, with `facts: {"attempts" => [...], "lead" => {...}}`.

- [ ] **Step 4: Run the tests to verify they pass, lint, commit**

```bash
bin/rails test test/lib/services/books/covers/sweep
bundle exec standardrb app/lib/services/books/covers/sweep config/initializers/book_covers.rb test/lib/services/books/covers/sweep
git add -A app/lib/services/books/covers/sweep config/initializers/book_covers.rb test
git commit -m "Books covers: the sweep's candidates and per-book run"
```

---

### Task 9: The sweep's jobs (§6)

**Files:**
- Create (generators): `bin/rails generate sidekiq:job books/covers/sweep_scheduler`,
  `bin/rails generate sidekiq:job books/covers/sweep_book`, `bin/rails generate sidekiq:job books/covers/sweep_fetch`
- Modify: `config/schedule.yml`, `config/sidekiq.yml` (queue `book_covers`), `lib/tasks/books/covers.rake`
- Test: the three generated job tests, a rake test if the file's neighbours have one

**Interfaces:**
- Consumes: `Candidates`, `InFlight`, `FetchBudget`, `RunBook` (Task 8); `Books::Goodreads::GateTurn`,
  `Books::Goodreads::FetchGate`, `Services::Books::GoodreadsPages::FetchPage.call(goodreads_book_id:, refresh:)`.
- Produces:
  - `Books::Covers::SweepSchedulerJob#perform` (cron `books_cover_sweep_scheduler`, `"* * * * *"`): returns unless
    `sweep_enabled`; returns while queue `book_covers` holds `>= sweep_low_water`; else
    `Candidates.ids(limit: sweep_batch_size, exclude: InFlight#ids)`, marks them in flight, enqueues
    `SweepBookJob` for each.
  - `Books::Covers::SweepBookJob#perform(book_id)` (queue `book_covers`): missing book or not `eligible?` → clear
    the mark and return; `RunBook.call(book:)`; `:done` → clear the mark; `:needs_fetch` → enqueue
    `SweepFetchJob.perform_async(book_id, goodreads_book_id)`.
  - `Books::Covers::SweepFetchJob#perform(book_id, goodreads_book_id, due = false)` (queue `goodreads_fetch`):
    missing book → clear the mark, return; `FetchBudget#spent?` → `perform_at` next UTC midnight and `touch` the
    mark; `GateTurn.call(gate:, due:)`: `:wait` → `perform_in(wait, ..., true)`; `:refused` → `perform_at`
    `gate.reopens_at`; `:fetch` → `FetchBudget#take!`, `FetchPage.call(goodreads_book_id:, refresh: true)`,
    `GateTurn.after_fetch`; outcomes `:blocked`/`:fetcher_down`/`:unavailable` → clear the mark, no ledger row
    (the book is picked again later); otherwise `RunBook.call(book:, fetched: true)` and clear the mark.
  - Rake `books:covers:resweep[ids|all]`: deletes the sweep ledger rows (`provider = 'sweep'`) of the given ids
    (space-separated) or of every book, after printing the count; `all` asks for no confirmation but prints first.

- [ ] **Step 1: Write the failing tests**

Scheduler: disabled → enqueues nothing; enabled with two candidates → two `SweepBookJob`s and both in flight;
queue at low water → nothing; an in-flight id is not enqueued again. Book job: `:done` clears the mark;
`:needs_fetch` enqueues the fetch job; a deleted book clears the mark and does not raise (Review Focus 4). Fetch
job: budget spent → rescheduled for midnight UTC; gate `:wait` → rescheduled with `due: true`; a found fetch runs
`RunBook` with `fetched: true` and clears the mark; `:blocked` calls `after_fetch`, clears the mark, writes no row;
a deleted book returns quietly. Inject `FakeRedis` for `InFlight`, `FetchBudget` and `FetchGate` (constructor
`redis:`), never `REDIS_POOL`.

- [ ] **Step 2: Run them to verify they fail**

Run: `bin/rails test test/sidekiq/books/covers`
Expected: FAIL.

- [ ] **Step 3: Implement the jobs, the cron entry, the queue and the rake task**

- [ ] **Step 4: Run them to verify they pass**

Run: `bin/rails test test/sidekiq/books/covers test/lib/services/books/covers`
Expected: PASS.

- [ ] **Step 5: Launch step, lint, commit**

Add a `docs/launch-todo.md` section 4 step "Covers: turn on the sweep" (after the reparse step: set
`BOOKS_COVER_SWEEP_ENABLED=1`; the ranked tier needs at most ~400 Goodreads fetches; watch `books.cover` sweep
rows with `provider = 'sweep'`). Update the section 4 "Shared bottlenecks" Goodreads line to name the sweep's
1,000-a-day share.

```bash
bundle exec standardrb app/sidekiq/books/covers lib/tasks/books/covers.rake test/sidekiq/books/covers
git add -A app/sidekiq/books/covers config/schedule.yml config/sidekiq.yml lib/tasks/books/covers.rake test ../docs/launch-todo.md
git commit -m "Books covers: paced sweep jobs with their own Goodreads budget"
```

---

### Task 10: The `books.cover` agent queue (§7)

**Files:**
- Create: `app/lib/services/books/queue_types/cover.rb`, `config/mcp/books/prompts/enrichment/cover.md.erb`
- Modify: `app/lib/services/enrichment_queue/registry.rb` (`TYPE_NAMES`), `app/models/duplicate_candidate.rb`
  (`source` enum gains `agent: 6`), `config/api/v1/admin_openapi.yaml` (the duplicate `source` enum at the
  `[identifier_collision, external_key_collision, ai, human, bulk_verify, ol_backfill]` line)
- Test: `test/lib/services/books/queue_types/cover_test.rb`, plus whatever pins the registry's kinds or the
  duplicate source list (`grep -rn "ol_backfill\|books.author_facts" test`)

**Interfaces:**
- Consumes: `Rules.needs_cover_sql`, `Attach`, `Ledger` (Task 1); the sweep row and its `lead` (Task 8);
  `Services::DuplicateCandidates::Flag.call(item_type:, ids:, source:, evidence:)`; `BookScope`.
- Produces: `Services::Books::QueueTypes::Cover < Services::EnrichmentQueue::Type`, `extend BookScope`;
  `kind "books.cover"`, `label "Book cover"`, `PROMPT_VERSION = 1` and `version` returns it,
  `target_class ::Books::Book`.
  - `candidates(scope:)`: `base_relation(scope:)` and `Rules.needs_cover_sql` and a sweep row exists.
  - `priority_sql` (an `integer` column, lower first; spec §7: no-cover books before upgradeable ones across the
    whole scope, then rank, then users, then a lead first):
    `(small ? 10_000_000 : 0) + base * 2 + (lead ? 0 : 1)`, where `base` is the rank for a ranked book and
    `UNRANKED_PRIORITY + (999_999 - LEAST(user_list_users_count, 999_999))` for an unranked one, `small` is "has a
    primary image" (a candidate's primary image is always an upgradeable one), and `lead` is "the latest sweep row
    has `facts -> 'lead'`". Maximum ~14M, inside `integer`. `priority_for(book)` computes the same value in Ruby
    (a test asserts the two agree for a ranked, an unranked, a small-cover and a lead book).
  - `answer_schema`: object, `additionalProperties: false`, properties `image_url` (string, uri),
    `source_page_url` (string, uri), `duplicate_of_book_id` (integer); `oneOf` requiring `image_url` +
    `source_page_url`, or `duplicate_of_book_id`.
  - `apply(request)`: `image_url` → `Attach(source: "agent", url:, metadata: {"source_page_url" => ...})` then
    `Ledger.record(mode: :agent, provider: "agent", ...)`; `:applied`/`:nothing_to_apply` succeed;
    `:refused`/`:failed` return a failed Result with the reason. `duplicate_of_book_id` → `Flag.call(item_type:
    "Books::Book", ids: [book.id, other], source: :agent, evidence: {"queue_request_id" => request.id})`, a ledger
    row `nothing_to_apply` reason `"duplicate"`, success.

- [ ] **Step 1: Write the failing tests**

Modelled on `origin_test.rb`: candidates need a sweep row and no usable cover; ranked scope; priority order (no
cover before small cover, lead first, unranked by users); `still_needed?` follows the cover; `payload` carries
title, authors, year, identifiers, the Goodreads page facts, the public URL, the sweep row's attempts and `lead`;
`answer_schema` rejects an answer with both or neither shape (`JSONSchemer`); `apply` with an image URL attaches
(stubbed download) and writes an `agent` row; a refused image fails with the reason; `duplicate_of_book_id`
raises a pending `DuplicateCandidate` with source `agent` and closes with `nothing_to_apply`; a Fill over two
books creates two requests (`Services::EnrichmentQueue::Fill.call(kind: "books.cover", scope: "all")`).

- [ ] **Step 2: Run them to verify they fail**

Run: `bin/rails test test/lib/services/books/queue_types/cover_test.rb`
Expected: FAIL.

- [ ] **Step 3: Implement the type, the registry entry, the enum value and the prompt**

The prompt follows `origin.md.erb`'s claim/submit/skip loop (same 409/422/404 paragraphs, `limit` 5) with the
spec's §7 rules: judge `payload.lead` first by opening the image; the cover must show this book (title/author
legible, or the page names this exact book); any edition including original-language ones; never a box set,
omnibus, study guide, film poster, author photo or AI image; prefer the largest image; try the payload's
identifiers (Goodreads, Open Library, publisher, national library catalogues) before a web search; answer
`duplicate_of_book_id` when the book is another catalogue book under another title, after checking it with
`search_admin_books`; skip with what was searched when nothing is found. "You are authorised to act without
asking me."

- [ ] **Step 4: Run the tests to verify they pass**

Run: `bin/rails test test/lib/services/books/queue_types test/lib/services/enrichment_queue test/models/duplicate_candidate_test.rb test/integration/api`
Expected: PASS.

- [ ] **Step 5: Launch step, lint, commit**

Add a `docs/launch-todo.md` section 4 step "Covers: work the agent queue" (after the sweep finishes the ranked
tier: `bin/rails "enrichment_queue:fill[books.cover,ranked]"`, then Copy prompt on `/admin/enrichment_queues`;
later `all`).

```bash
bundle exec standardrb app/lib/services/books/queue_types/cover.rb app/models/duplicate_candidate.rb test/lib/services/books/queue_types/cover_test.rb
git add -A app config test ../docs/launch-todo.md
git commit -m "Books covers: the books.cover agent queue"
```

---

### Task 11: `set_book_cover` admin operation and MCP tool (§8)

**Files:**
- Create: `app/controllers/api/v1/admin/books/book_covers_controller.rb`
- Modify: `config/routes.rb` (beside `post "books/:id/identifiers"`: `post "books/:id/cover", to:
  "book_covers#create", constraints: {id: /\d+/}`), `config/api/v1/admin_openapi.yaml` (operation `setBookCover`
  with `x-mcp`, request schema `BookCoverRequest`, response `AdminBookCoverWrite`)
- Test: `test/controllers/api/v1/admin/books/book_covers_controller_test.rb`; update the pins in
  `test/lib/mcp/admin_catalog_test.rb` and `test/lib/mcp/tool_directory_test.rb`; run
  `test/integration/api/v1/operation_scope_contract_test.rb` and `test/integration/api/v1/admin_contract_coverage_test.rb`

**Interfaces:**
- Consumes: `Attach(..., override: true)`, `Ledger` (Task 1).
- Produces: `POST /api/v1/admin/books/:id/cover` body `{image_url, source_page_url?}`, scope
  `books:admin:write`, policy `Books::BookPolicy#update?`; 201 `{data: {book_id, image_id, width, height, source:
  "admin_mcp", replaced_image_id}}`; 422 with the refusal or failure reason; 404 unknown book; 400 bad body
  (unknown fields, non-http URL). MCP tool name `set_book_cover`, not destructive.

- [ ] **Step 1: Write the failing tests**

Controller: 201 replaces a 300px cover, old image kept non-primary, ledger row mode `agent` provider
`admin_mcp` with `replaced_image_id`; 422 for a 60×40 image; 404 for an unknown id; 400 for an unknown field and
for `ftp://` URL; 403 without the write scope. Catalog pins gain `set_book_cover`; the admin tool count goes up by one.

- [ ] **Step 2: Run them to verify they fail**

Run: `bin/rails test test/controllers/api/v1/admin/books/book_covers_controller_test.rb test/lib/mcp`
Expected: FAIL.

- [ ] **Step 3: Implement the controller (pattern: `IdentifiersController#add_identifier`, `require_scopes`,
  `text_param!`, `find_record`, `log_change`), the route and the OpenAPI operation**

`x-mcp.description` (for a model): sets the book's cover from an image URL, replacing any cover, keeping the old one
as a non-primary image an admin can restore; images under 80px or of the wrong shape are refused (422); use it for
one book a person asked about, and the `books.cover` queue for bulk work; pass the page the image came from as
`source_page_url`.

- [ ] **Step 4: Run the tests to verify they pass**

Run: `bin/rails test test/controllers/api/v1/admin/books test/lib/mcp test/integration/api/v1 test/controllers/api/mcp_admin_controller_test.rb`
Expected: PASS.

- [ ] **Step 5: Lint and commit**

```bash
bundle exec standardrb app/controllers/api/v1/admin/books/book_covers_controller.rb test/controllers/api/v1/admin/books/book_covers_controller_test.rb
git add -A app config test
git commit -m "Admin API and MCP: set_book_cover"
```

---

### Task 12: Feature doc and the full check

**Files:**
- Create: `docs/features/book-covers.md` (sources and their order, the rules, the sweep, the queue, the admin
  tool, the config/ENV names, the rake tasks, the launch steps by name)
- Modify: `docs/features/enrichment-queue.md` (the `books.cover` type), `docs/features/mcp-server.md` (only if it
  lists admin tools by name), `docs/features/amazon-creators-api.md` (book covers now go through the cover rules)

- [ ] **Step 1: Write the docs** (code is the source of truth: describe behaviour and where it lives, no per-class files)

- [ ] **Step 2: Run the whole suite and lint**

Run: `bin/rails test` and `bundle exec standardrb` and `CI=1 bin/rails zeitwerk:check`
Expected: 0 failures, 0 errors, no new warning lines, standardrb clean, zeitwerk OK.

- [ ] **Step 3: Commit**

```bash
git add ../docs/features
git commit -m "Docs: book covers"
```
