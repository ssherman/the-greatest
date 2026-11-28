# Affiliate Buy Links Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Books show "Bookshop.org" and "Amazon" buy links (no prices) on the book page and on book cards, pointing at the best current printing, kept fresh by a ranked-first Amazon refresh and a Bookshop.org stock check.

**Architecture:** A new global `buy_links` table holds one row per item per store. A pure query picks the buy edition; a sync service writes the Amazon row from it after every Amazon enrichment and marks the Bookshop.org row due for a check. Two cron schedulers keep shallow queues full, ranked books first: one drives the existing Amazon enrichment on its own rate-limited capsule, the other checks Bookshop.org through the page fetcher. Two ViewComponents render the rows.

**Tech Stack:** Rails 8, PostgreSQL, Sidekiq + sidekiq-cron capsules, `DistributedRateLimiter` (Redis), `PageFetcher::Client`, ViewComponent, DaisyUI 5 / Tailwind 4, Minitest + Mocha + fixtures, Playwright.

**Spec:** `docs/superpowers/specs/2026-11-28-affiliate-buy-links-design.md`

## Global Constraints

- All Rails commands run from `web-app/`. Generators for models, jobs (`bin/rails generate sidekiq:job books/<name>`, never `generate job`) and components (`bin/rails generate view_component:component <Name> <args>`).
- `bin/rails db:migrate` runs annotaterb; commit the annotation changes with the migration. Never set `ANNOTATERB_SKIP_ON_DB_TASKS`. Delete only annotation lines for columns this branch's `schema.rb` lacks.
- Services live in `web-app/app/lib/services/`, return `Result = Struct.new(:success?, :data, :errors, keyword_init: true)`. Jobs live in `web-app/app/sidekiq/`.
- Rails 8 enum syntax: `enum :store, {amazon: 0, bookshop_org: 1}`.
- No prices displayed anywhere. No click tracking. Links go straight to the store.
- Amazon URL: `https://www.amazon.com/dp/<ASIN>?tag=<ENV["AMAZON_PRODUCT_API_PARTNER_KEY"]>`. Bookshop.org URL: `https://bookshop.org/a/<bookshop_affiliate_id>/<ISBN-13>`, id `"105133"`.
- Links: `target="_blank"`, `rel="sponsored noopener"`. Bookshop.org before Amazon.
- Amazon disclosure sentence, verbatim: "As an Amazon Associate we earn from qualifying purchases."
- No Amazon calls for music or games from this work; their import-time enrichment is untouched.
- Tests never reach real Redis (CI has none): inject `::Books::OpenLibrary::FakeRedis.new` or keep the limiter disabled in test. Before claiming green, run touched tests with `REDIS_URL=redis://localhost:6390/0`.
- Stub all HTTP (Amazon via the existing WebMock stubs, page fetcher via Mocha on `PageFetcher::Client#fetch`). Minitest 6: `assert_nil`, never `assert_equal nil`.
- Public repo: docs and commit messages describe what the code does with Bookshop.org pages, nothing more.
- DaisyUI 5 only; none of the ten removed v4 classes (`test/lint/daisyui_v4_classes_test.rb` enforces it).
- Done means `bin/rails test`, `bundle exec standardrb` and the new Playwright spec pass.

## Review Focus

1. **A book whose only physical editions are not English** must still get an Amazon link (fallback), while a book with any English (or unknown-language) physical edition never links a translation. Test in Task 3.
2. **A Bookshop.org fetch that is neither 200-on-a-product-page nor 404** (403 challenge, 5xx, a 200 that is not `/p/…`, a fetcher exception) must leave the row unchanged and retry, never mark it `unavailable`. Test in Task 5.
3. **Merging two books that both have buy-link rows** must not violate the unique index, and keeps the target's rows. Test in Task 1.
4. **A card page whose query forgot to preload `buy_links`** must fail loudly in tests rather than silently N+1. Test in Task 8.
5. **An admin pin or hide survives the next Amazon sync and Bookshop.org check.** Tests in Tasks 4 and 5.

---

### Task 1: `BuyLink` model, store registry, configuration, merger

**Files:**
- Create: migration + `web-app/app/models/buy_link.rb` (via `bin/rails generate model BuyLink`)
- Create: `web-app/app/lib/buy_links/stores.rb`, `web-app/app/lib/buy_links/stores/amazon.rb`, `web-app/app/lib/buy_links/stores/bookshop_org.rb`
- Create: `web-app/config/initializers/buy_links.rb`
- Modify: `web-app/app/models/books/book.rb` (association), `web-app/app/models/books/edition.rb` (association)
- Modify: `web-app/app/lib/books/book/merger.rb` (`merge_all_associations`, new `merge_buy_links`)
- Test: `web-app/test/models/buy_link_test.rb`, `web-app/test/lib/buy_links/stores_test.rb`, `web-app/test/lib/books/book/merger_test.rb`, fixture `web-app/test/fixtures/buy_links.yml`

**Interfaces:**
- Produces:
  - Table `buy_links`: `purchasable_type` string not null, `purchasable_id` bigint not null, `store` integer not null, `code` string null, `status` integer not null default 0, `checked_at` datetime null, `legacy_code` string null, `pinned_code` string null, `hidden` boolean not null default false, `variantable_type` string null, `variantable_id` bigint null, timestamps. Unique index `(purchasable_type, purchasable_id, store)`; index `(store, status, checked_at)`.
  - `BuyLink`: `belongs_to :purchasable, polymorphic: true`; `belongs_to :variantable, polymorphic: true, optional: true`; `enum :store, {amazon: 0, bookshop_org: 1}`; `enum :status, {unchecked: 0, available: 1, unavailable: 2}`; `DISPLAY_ORDER = %w[bookshop_org amazon].freeze`; `#effective_code -> String|nil` (pinned_code presence, else code); `#url -> String|nil`; `#display_name -> String`; `#displayable? -> Boolean`; `BuyLink.for_display(links) -> Array<BuyLink>` (displayable ones, in `DISPLAY_ORDER`).
  - `BuyLinks::Stores.for(store) -> class` (raises `KeyError` on unknown); each store class has `.display_name -> String` and `.url_for(code) -> String`.
  - `Books::Book has_many :buy_links, as: :purchasable, dependent: :delete_all`; `Books::Edition has_many :buy_links, as: :variantable, dependent: :nullify`.
  - `Rails.application.config.x.buy_links` with: `bookshop_affiliate_id` ("105133"), `books_refresh_enabled` (`ENV["BOOKS_AMAZON_REFRESH_ENABLED"]` in `%w[1 true]`), `bookshop_checks_enabled` (`ENV["BOOKS_BOOKSHOP_CHECKS_ENABLED"]` in `%w[1 true]`), `refresh_interval` (90.days), `bookshop_recheck_interval` (90.days), `scheduler_low_water` (10), `scheduler_batch_size` (50), `refresh_books_per_minute` (20), `card_line_enabled` (true), `first_pass_cutoff` (`Time.iso8601(ENV["BOOKS_AMAZON_FIRST_PASS_CUTOFF"])` when set, else nil: books enriched before it are due, so the first pass also covers the October and November books). `Rails.application.config.x.amazon.requests_per_second`: `ENV.fetch("AMAZON_REQUESTS_PER_SECOND", "1").to_f`, but `nil` when `Rails.env.test?`.

`displayable?` rules (the spec's 5.3 render rules):
- false when `hidden` or `effective_code` blank;
- true when `pinned_code` present;
- amazon: `available?`;
- bookshop_org: `available?`, or `unchecked? && code == legacy_code`.

- [ ] **Step 1: Generate the model and write the migration** with the columns and indexes above (`null: false` and defaults as listed). Run `bin/rails db:migrate` and keep the annotation changes.

- [ ] **Step 2: Write the failing model and store tests**

```ruby
# test/models/buy_link_test.rb
test "amazon url uses the partner tag" do
  ENV.stubs(:[]).with("AMAZON_PRODUCT_API_PARTNER_KEY").returns("tag-20")
  link = BuyLink.new(store: :amazon, code: "0385474547", status: :available)
  assert_equal "https://www.amazon.com/dp/0385474547?tag=tag-20", link.url
end

test "bookshop url uses the affiliate id" do
  link = BuyLink.new(store: :bookshop_org, code: "9780385474542")
  assert_equal "https://bookshop.org/a/105133/9780385474542", link.url
end

test "pinned code wins over code" do
  link = BuyLink.new(store: :bookshop_org, code: "9780000000001", pinned_code: "9780385474542")
  assert_equal "9780385474542", link.effective_code
  assert link.displayable?
end

test "displayable rules" do
  refute BuyLink.new(store: :amazon, code: "X", status: :unchecked).displayable?
  assert BuyLink.new(store: :amazon, code: "X", status: :available).displayable?
  refute BuyLink.new(store: :amazon, code: "X", status: :available, hidden: true).displayable?
  assert BuyLink.new(store: :bookshop_org, code: "978A", legacy_code: "978A", status: :unchecked).displayable?
  refute BuyLink.new(store: :bookshop_org, code: "978B", legacy_code: "978A", status: :unchecked).displayable?
  refute BuyLink.new(store: :bookshop_org, code: nil, legacy_code: "978A", status: :unavailable).displayable?
end

test "for_display orders bookshop before amazon and drops non-displayable" do
  amazon = BuyLink.new(store: :amazon, code: "X", status: :available)
  bookshop = BuyLink.new(store: :bookshop_org, code: "978A", status: :available)
  hidden = BuyLink.new(store: :bookshop_org, code: "978A", status: :available, hidden: true)
  assert_equal [bookshop, amazon], BuyLink.for_display([amazon, bookshop])
  assert_equal [amazon], BuyLink.for_display([amazon, hidden])
end

test "one row per purchasable and store" do
  # duplicate of fixture row for the same book + store raises ActiveRecord::RecordNotUnique
end
```

`stores_test.rb`: `BuyLinks::Stores.for(:amazon)` is `BuyLinks::Stores::Amazon`, `.for("bookshop_org")` is `BuyLinks::Stores::BookshopOrg`, `.for(:kobo)` raises `KeyError`; display names are `"Amazon"` and `"Bookshop.org"`.

- [ ] **Step 3: Run them to see them fail.** `bin/rails test test/models/buy_link_test.rb test/lib/buy_links/stores_test.rb` → FAIL (constants/methods missing).

- [ ] **Step 4: Implement** the model methods, the store registry (a frozen Hash from store name to class), the initializer (`Rails.application.configure do … end`, as `config/initializers/api.rb` does) and the two associations.

- [ ] **Step 5: Run them to see them pass.**

- [ ] **Step 6: Write the failing merger test** in `test/lib/books/book/merger_test.rb`: source has an amazon and a bookshop_org row, target has only an amazon row. After merge: target has exactly two rows; its amazon row is its own original (id unchanged); the bookshop_org row is the source's, now `purchasable_id == target.id`; no `RecordNotUnique`.

- [ ] **Step 7: Implement `merge_buy_links`** (rows for stores the target lacks move with `update_all(purchasable_id: target.id)`; the rest are deleted), call it from `merge_all_associations` next to `merge_external_links`, and record `@stats[:buy_links]`. Run the merger tests → PASS.

- [ ] **Step 8: Commit** (`feat(buy-links): BuyLink model, store registry, config, merger`).

---

### Task 2: One rate limiter for every Amazon call

**Files:**
- Create: `web-app/app/lib/services/amazon/rate_limit.rb`
- Modify: `web-app/app/lib/services/amazon/client.rb` (`search_items`, `get_items`)
- Test: `web-app/test/lib/services/amazon/rate_limit_test.rb`, `web-app/test/lib/services/amazon/client_test.rb`

**Interfaces:**
- Consumes: `config.x.amazon.requests_per_second` (Task 1).
- Produces: `Services::Amazon::RateLimit.acquire!(redis: nil) -> void`. No-op when `requests_per_second` is nil; otherwise a blocking `DistributedRateLimiter.new(key: "amazon:creators_api", limit: <rps rounded up to an Integer, minimum 1>, window: <limit / rps>, redis:)`. `Client#search_items` and `#get_items` call it before the HTTP call.

- [ ] **Step 1: Write the failing tests.** `rate_limit_test.rb`: with `requests_per_second` stubbed to nil, `DistributedRateLimiter.expects(:new).never`; with it stubbed to `1.0`, `DistributedRateLimiter.expects(:new).with(has_entries(key: "amazon:creators_api", limit: 1, window: 1.0)).returns(limiter)` and `limiter.expects(:acquire!)`. `client_test.rb`: `Services::Amazon::RateLimit.expects(:acquire!).once` around one stubbed `search_items` call.
- [ ] **Step 2: Run to see them fail.**
- [ ] **Step 3: Implement.** Stub config with `Rails.application.config.x.amazon.stubs(:requests_per_second)`.
- [ ] **Step 4: Run them, then the whole Amazon area:** `bin/rails test test/lib/services/amazon test/lib/services/music test/lib/services/games test/lib/services/books` → PASS.
- [ ] **Step 5: Commit** (`feat(amazon): one rate limiter for every Creators API call`).

---

### Task 3: Picking the buy edition

**Files:**
- Create: `web-app/app/lib/books/buy_edition_query.rb`
- Test: `web-app/test/lib/books/buy_edition_query_test.rb`

**Interfaces:**
- Consumes: `Services::Books::AmazonProductService::PHYSICAL_BINDINGS`, `Books::Edition#metadata["amazon"]`, `#popularity`, `#language`, edition identifiers `books_edition_asin`.
- Produces: `Books::BuyEditionQuery.new(book:, fresh_edition_ids: []).call -> Books::Edition | nil`; `Books::BuyEditionQuery.new_listing?(edition) -> Boolean` (any `metadata.dig("amazon","offersV2","listings")` entry with `condition.value == "New"`); `Books::BuyEditionQuery.asin_for(edition) -> String|nil` (its `books_edition_asin` identifier value).

Selection, in order (spec 5.2): candidates are the book's editions whose `book_binding` is in `PHYSICAL_BINDINGS` and that have an ASIN. If any candidate's language is English (`iso_639_1 == "en"`) or unknown (`language_id` nil), drop the others. Sort by `[fresh ? 0 : 1, new_listing ? 0 : 1, popularity || Float::INFINITY, id]` and take the first, where fresh means `fresh_edition_ids.empty? || fresh_edition_ids.include?(id)`. Preload identifiers and language (one query each, not per edition).

- [ ] **Step 1: Write the failing tests** (build editions in the test with `book.editions.create!` plus ASIN identifiers; check fixture names for a book and `languages(:english)`/`languages(:french)` first):
  - `test "lowest sales rank wins among New-listing physical editions"` → rank 500 New beats rank 9_000 New.
  - `test "a New listing beats a better rank that is used-only"` → rank 9_000 New beats rank 500 used-only.
  - `test "falls back to used-only when no edition has a New listing"` → returns the rank-500 used-only edition.
  - `test "never picks ebook or audiobook"` → only an ebook and an audiobook → `assert_nil`.
  - `test "skips an edition without an ASIN"`.
  - `test "an English or unknown-language edition beats a better-ranked translation"` → French rank 10 New vs English rank 900 New → English.
  - `test "a book with only translations still gets one"` → only French → French. *(Review Focus 1)*
  - `test "fresh editions beat stale ones"` → `fresh_edition_ids: [b.id]`, stale `a` has better rank → `b`.
  - `test "nil popularity sorts last"`.
- [ ] **Step 2: Run to see them fail.**
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run to see them pass.**
- [ ] **Step 5: Commit** (`feat(buy-links): pick the buy edition`).

---

### Task 4: Sync after every Amazon enrichment, with a per-book lock

**Files:**
- Create: `web-app/app/lib/services/books/buy_links/sync.rb`
- Modify: `web-app/app/lib/services/books/amazon_product_service.rb` (override `call`; remove `attach_book_affiliate_link` from `after_persist` and delete the method)
- Modify: `web-app/app/sidekiq/books/amazon_product_enrichment_job.rb`, `web-app/app/lib/workflows/books/steps/amazon.rb` (handle the locked result)
- Test: `web-app/test/lib/services/books/buy_links/sync_test.rb`, `web-app/test/lib/services/books/amazon_product_service_test.rb`, the job and step tests

**Interfaces:**
- Consumes: `Books::BuyEditionQuery` (Task 3), `BuyLink` (Task 1).
- Produces:
  - `Services::Books::BuyLinks::Sync.call(book:, fresh_edition_ids: []) -> Result` with `data: {amazon: BuyLink|nil, bookshop: BuyLink|nil}`.
  - `Services::Books::AmazonProductService.call(book:)` returns `{success: false, locked: true, error: "Book <id> is already being enriched"}` when another process holds the book's lock; otherwise the existing result. Every successful run (including "No products found" and "No matching products found") then runs `Sync` with the ids of the editions persisted this run; a failed run does not.

Sync rules:
- Amazon row (`find_or_initialize_by(store: :amazon)` on `book.buy_links`): skipped entirely when `pinned_code` present or `hidden`. Otherwise, with a picked edition: `code = asin_for(edition)`, `variantable = edition`, `status = :available`, `checked_at = now`. With none: `code = nil`, `variantable = nil`, `status = :unavailable`, `checked_at = now`.
- Bookshop.org row: when the Amazon code changed (including first creation), or the book has no bookshop_org row, ensure a row exists and set `checked_at = nil` so Task 6's scheduler checks it. Never touch a pinned or hidden bookshop_org row, and never clear `legacy_code` or `code`.
- Lock: `pg_try_advisory_lock(<namespace int constant>, book.id)` on the two-key form, released in `ensure`, uncached, following `Services::EnrichmentQueue::Apply#acquire_lock`/`#release_lock`. Tests stub the lock method.
- Locked result: the enrichment job and the workflow step raise (their retries take it later), and do **not** stamp `amazon_enriched_at`.

- [ ] **Step 1: Write the failing Sync tests:**
  - `test "creates an available amazon row from the picked edition and marks bookshop due"` → amazon `code` = edition ASIN, `status` available; bookshop row exists with `checked_at` nil.
  - `test "unchanged amazon code leaves a checked bookshop row alone"` → bookshop `checked_at` keeps its value.
  - `test "changed amazon code makes the bookshop row due again"`.
  - `test "no candidate edition marks the amazon row unavailable"`.
  - `test "a pinned or hidden amazon row is never rewritten"` *(Review Focus 5)*.
  - `test "keeps legacy_code on the bookshop row"`.
- [ ] **Step 2: Run to see them fail.**
- [ ] **Step 3: Implement `Sync`.**
- [ ] **Step 4: Write the failing service, job and step tests:** service calls `Sync` with the persisted edition ids after a stubbed successful run, with `[]` after a "No products found" run, and not at all after an Amazon API failure; no book-level `ExternalLink` with `source: :amazon` is created any more; locked → `{locked: true}` and `Sync` not called; job and step raise on locked and leave `amazon_enriched_at` nil.
- [ ] **Step 5: Implement the `call` override, the lock and the caller changes.** Update the comment block on the job/step pair: they must stay in step.
- [ ] **Step 6: Run** `bin/rails test test/lib/services/books test/sidekiq/books test/lib/workflows` → PASS.
- [ ] **Step 7: Commit** (`feat(buy-links): sync buy links after Amazon enrichment, one enrichment per book at a time`).

---

### Task 5: Bookshop.org check

**Files:**
- Create: `web-app/app/lib/services/books/buy_links/bookshop_check.rb`
- Create: `web-app/app/sidekiq/books/bookshop_check_job.rb` (generator)
- Modify: `web-app/config/initializers/sidekiq.rb` (capsule `bookshop_check`, concurrency 1, queues `%w[bookshop_check]`)
- Test: `web-app/test/lib/services/books/buy_links/bookshop_check_test.rb`, `web-app/test/sidekiq/books/bookshop_check_job_test.rb`

**Interfaces:**
- Consumes: `BuyLink`, `Books::BuyEditionQuery.asin_for`, `::Books::Isbn.normalize(raw) -> Normalized(isbn13:, isbn10:) | nil`, `PageFetcher::Client#fetch(url, ...) -> PageFetcher::Page` (`status`, `final_url`).
- Produces:
  - `Services::Books::BuyLinks::BookshopCheck.call(book:, client: PageFetcher::Client.new) -> Result` with `data: {link: BuyLink, outcome: :available | :unavailable | :skipped}`; raises `Services::Books::BuyLinks::BookshopCheck::Inconclusive` (a `StandardError`) on any answer that is not a product page or a 404, and lets `PageFetcher::Exceptions::Error` propagate.
  - `Books::BookshopCheckJob#perform(book_id)`, `sidekiq_options queue: :bookshop_check, retry: 5`; `sidekiq_retries_exhausted` stamps the row's `checked_at` (status untouched) so the scheduler moves on.

Candidate order (spec 5.3), de-duplicated, ISBN-13 only:
1. the ISBN-13 of the Amazon row's `variantable` edition (its `books_edition_isbn13` identifier, else `Books::Isbn.normalize(asin)&.isbn13`);
2. the row's `legacy_code`;
3. the ISBN-13s of the book's other physical editions, in `popularity` order (nil last).

For each candidate fetch `"https://bookshop.org/a/#{affiliate_id}/#{isbn13}"`:
- `status == 200` and `URI(final_url).path.start_with?("/p/")` → available: `code = isbn13`, `variantable` = the edition it came from (nil for the legacy code), `status = :available`, `checked_at = now`; stop.
- `status == 404` → next candidate.
- anything else → raise `Inconclusive` without writing. *(Review Focus 2)*
- No candidate available → `status = :unavailable`, `code = nil`, `checked_at = now`, `legacy_code` kept.
- Pinned or hidden row → `outcome: :skipped`, no fetch. *(Review Focus 5)*

- [ ] **Step 1: Write the failing tests** with `client = mock` and `client.expects(:fetch).with("https://bookshop.org/a/105133/<isbn>", anything)` returning `PageFetcher::Page`-shaped stubs:
  - `test "the buy edition's ISBN is tried first and wins when stocked"`.
  - `test "404 on the buy edition falls through to the legacy code"`.
  - `test "falls through to other editions by sales rank"`.
  - `test "a B0 ASIN with no ISBN-13 skips straight to the next candidate"` → no fetch for it.
  - `test "nothing stocked marks the row unavailable and keeps legacy_code"`.
  - `test "a 403 raises Inconclusive and writes nothing"`; same for `500` and for `200` with `final_url` `https://bookshop.org/` (not `/p/`); `PageFetcher::Exceptions::TimeoutError` propagates and writes nothing.
  - `test "pinned or hidden rows are skipped without fetching"`.
  - Job: `test "retries exhausted stamps checked_at only"`.
- [ ] **Step 2: Run to see them fail.**
- [ ] **Step 3: Implement the service, the job and the capsule.**
- [ ] **Step 4: Run to see them pass.**
- [ ] **Step 5: Commit** (`feat(buy-links): check Bookshop.org stock through the page fetcher`).

---

### Task 6: Ranked-first schedulers

**Files:**
- Create: `web-app/app/lib/books/amazon_refresh_due_query.rb`, `web-app/app/lib/books/bookshop_check_due_query.rb`
- Create (generator): `web-app/app/sidekiq/books/amazon_refresh_job.rb`, `web-app/app/sidekiq/books/amazon_refresh_scheduler_job.rb`, `web-app/app/sidekiq/books/bookshop_check_scheduler_job.rb`
- Modify: `web-app/config/initializers/sidekiq.rb` (capsule `amazon_refresh`, concurrency 1, queues `%w[amazon_refresh]`), `web-app/config/schedule.yml` (both schedulers, `cron: "* * * * *"`)
- Test: matching files under `web-app/test/lib/books/` and `web-app/test/sidekiq/books/`

**Interfaces:**
- Consumes: `config.x.buy_links.*` (Task 1), `Services::Books::AmazonProductService.call` and its locked result (Task 4), `Books::BookshopCheckJob` (Task 5), `::Books::RankingConfiguration.default_primary`.
- Produces:
  - `Books::AmazonRefreshDueQuery.new(limit:, now: Time.current).call -> Array<Integer>` book ids: due means `amazon_enriched_at IS NULL OR amazon_enriched_at < now - refresh_interval`, or, when `first_pass_cutoff` is set, `amazon_enriched_at < first_pass_cutoff`. Ranked (a `ranked_items` row in the default primary books configuration with non-null rank) in rank order first; only when that yields fewer than `limit`, top up with unranked due books in id order.
  - `Books::BookshopCheckDueQuery.new(limit:, now: Time.current).call -> Array<Integer>` book ids of `bookshop_org` rows that are not pinned or hidden and have `checked_at IS NULL OR checked_at < now - bookshop_recheck_interval`, ranked first by rank, then by row id.
  - `Books::AmazonRefreshSchedulerJob#perform`: returns unless `books_refresh_enabled`; returns if `Sidekiq::Queue.new("amazon_refresh").size >= scheduler_low_water`; else enqueues `Books::AmazonRefreshJob` for `AmazonRefreshDueQuery.new(limit: scheduler_batch_size).call`.
  - `Books::BookshopCheckSchedulerJob#perform`: same shape with `bookshop_checks_enabled`, queue `bookshop_check`, `BookshopCheckDueQuery`, `Books::BookshopCheckJob`.
  - `Books::AmazonRefreshJob#perform(book_id)`, `sidekiq_options queue: :amazon_refresh, retry: 3`: returns if the book's `amazon_enriched_at` is within the last day (a duplicate enqueue); waits on `DistributedRateLimiter.new(key: "amazon:refresh", limit: refresh_books_per_minute, window: 60.0)` (so imports keep the rest of the account's quota); calls `AmazonProductService`; a locked result returns without stamping; otherwise stamps `amazon_enriched_at` and raises on failure, as `Books::AmazonProductEnrichmentJob` does.

- [ ] **Step 1: Write the failing query tests:** a book enriched 10 days ago is due when `first_pass_cutoff` is 5 days ago and not due when it is nil; a due ranked book comes before a due unranked one even when the unranked one has a lower id; an unranked due book appears only when ranked due books are fewer than `limit`; a ranked book enriched 10 days ago is not due, one enriched 100 days ago is; rank order is respected; `BookshopCheckDueQuery` skips pinned and hidden rows and orders ranked first.
- [ ] **Step 2: Write the failing job tests:** scheduler does nothing when the switch is off; does nothing at or above low water (stub `Sidekiq::Queue.new("amazon_refresh")` to a double with `size`); enqueues one job per due id otherwise (wrap in `Sidekiq::Testing.fake! { }` and assert `Books::AmazonRefreshJob.jobs` args). Refresh job: skips a book enriched an hour ago; locked result leaves `amazon_enriched_at` untouched; success stamps it. Inject the refresh limiter (constructor default, test passes a stub) so no test reaches Redis.
- [ ] **Step 3: Run to see them fail.**
- [ ] **Step 4: Implement.**
- [ ] **Step 5: Run to see them pass,** then `REDIS_URL=redis://localhost:6390/0 bin/rails test test/lib/books test/sidekiq/books` → PASS.
- [ ] **Step 6: Commit** (`feat(buy-links): ranked-first Amazon refresh and Bookshop.org check schedulers`).

---

### Task 7: Legacy Bookshop.org import and day-one fill

**Files:**
- Create: `web-app/app/lib/services/books/buy_links/legacy_bookshop_import.rb`
- Create (generator): `web-app/app/sidekiq/books/buy_links_backfill_job.rb`
- Create: `web-app/lib/tasks/books/buy_links.rake`
- Test: `web-app/test/lib/services/books/buy_links/legacy_bookshop_import_test.rb`, `web-app/test/sidekiq/books/buy_links_backfill_job_test.rb`

**Interfaces:**
- Consumes: `LegacyBooks::Book` (`primary_bookshop_org_url`, legacy ids equal new ids), `Services::Books::BuyLinks::Sync` (Task 4).
- Produces:
  - `Services::Books::BuyLinks::LegacyBookshopImport.call(dry_run:, scope: LegacyBooks::Book.where.not(primary_bookshop_org_url: [nil, ""])) -> Result` with `data: {imported:, skipped_missing_book:, skipped_bad_url:, unchanged:}`. Parses the trailing ISBN-13 from `https://bookshop.org/a/<id>/<ean>`; for each book that exists in the new DB, `find_or_initialize_by(store: :bookshop_org)` and sets `legacy_code`; when the row has no `code`, also sets `code = legacy_code`, `status = :unchecked`, `checked_at = nil`. Never overwrites a row's existing `code`, pin or hide. Idempotent.
  - `Books::BuyLinksBackfillJob#perform(after_id = 0)`, queue `:low`: runs `Sync.call(book:)` for the next 500 books with at least one edition, ordered by id, after `after_id`, then re-enqueues itself with the last id until none remain. No Amazon calls.
  - Rake: `books:buy_links:import_legacy_bookshop[dry_run|apply]` (runs the import, prints the counts; aborts with a usage line otherwise) and `books:buy_links:backfill` (enqueues the job, prints what it queued).

- [ ] **Step 1: Write the failing tests.** Import: stub `scope` with an `OpenStruct`-like array (the legacy DB is not in test); a valid URL creates a displayable unchecked row; a book missing from the new DB counts `skipped_missing_book`; a malformed URL counts `skipped_bad_url`; an existing row with a checked `code` keeps it and only gains `legacy_code`; `dry_run: true` writes nothing; a second run reports everything `unchanged`. Backfill: two books with editions each get an amazon row; the job re-enqueues itself with the last id (`Sidekiq::Testing.fake!`); stops when there is nothing after `after_id`.
- [ ] **Step 2: Run to see them fail.**
- [ ] **Step 3: Implement the service, job and rake tasks.**
- [ ] **Step 4: Run to see them pass.**
- [ ] **Step 5: Commit** (`feat(buy-links): import legacy Bookshop.org EANs and fill from current editions`).

---

### Task 8: What readers see

**Files:**
- Create (generator): `web-app/app/components/buy_links/box_component.rb` + `.html.erb` (`bin/rails generate view_component:component BuyLinks::Box purchasable`), `web-app/app/components/buy_links/card_line_component.rb` + `.html.erb`
- Modify: `web-app/app/views/books/books/show.html.erb` (inside `data-testid="book-sidebar-card"`, after the first-published badge), `web-app/app/controllers/books/books_controller.rb#show` (`includes(:buy_links)`)
- Modify: `web-app/app/components/books/card_component.html.erb` (line above `card-actions`), `web-app/app/components/books/card_component.rb`
- Modify: every query feeding a card, adding `:buy_links` next to the existing `primary_image` preload: `Books::RankedBooksQuery`, `Books::GlobalCanonQuery`, `Books::BookSearchQuery`, `Books::SavedSearchQuery`, `Books::AuthorBooksQuery`, `Books::TopBooksForAuthorsQuery`, `Books::ListsController`, `Books::RankingArchivesController::ENTRY_PRELOAD`, and the queries behind `books/books/similar`, `recommendations/show`, `recommendations/search`, `Books::ReadingGoals::BookCardComponent` and `UserLists::Show::ItemComponent`
- Modify: `web-app/app/components/footer_component.rb` + `.html.erb` (books only)
- Test: `web-app/test/components/buy_links/box_component_test.rb`, `web-app/test/components/buy_links/card_line_component_test.rb`, `web-app/test/components/books/card_component_test.rb`, `web-app/test/components/footer_component_test.rb`, `web-app/e2e/tests/books/buy-links.spec.ts`

**Interfaces:**
- Consumes: `purchasable.buy_links`, `BuyLink.for_display`, `#url`, `#display_name`, `config.x.buy_links.card_line_enabled`.
- Produces: `BuyLinks::BoxComponent.new(purchasable:)` and `BuyLinks::CardLineComponent.new(purchasable:)`; both `render?` only when `BuyLink.for_display(purchasable.buy_links)` is non-empty. `CardLineComponent#render?` is also false when `card_line_enabled` is false. Both raise `ArgumentError, "buy_links not preloaded"` when `Rails.env.test?` and `purchasable.association(:buy_links).loaded?` is false; outside test they load it and log a warning.

Markup (approved mockups P3 and C2):
- Box: heading "Buy this book", one full-width `btn btn-sm btn-outline` per link with the store name and an external-link glyph, then `text-xs` "We may earn a commission." `data-testid="buy-links-box"`.
- Card line: `text-xs` "Buy: " then the store links separated by " · ", in a `relative z-10` wrapper so the stretched title link does not swallow the click. Short names: "Bookshop" and "Amazon". `data-testid="buy-links-card-line"`.
- Every link: `target: "_blank"`, `rel: "sponsored noopener"`.
- Footer (books domain only): "We earn a commission when you buy through links on this site. As an Amazon Associate we earn from qualifying purchases. Bookshop.org purchases support independent bookstores."

- [ ] **Step 1: Write the failing component tests:** box renders both links in Bookshop-then-Amazon order with the store URLs, `rel` containing `sponsored`, `target="_blank"`; renders nothing with no displayable rows; card line likewise, plus renders nothing when `card_line_enabled` is false; both raise when `buy_links` is not preloaded *(Review Focus 4)*; footer shows the Amazon sentence for `:books` and not for `:music`. Assert on links and attributes, not on CSS classes.
- [ ] **Step 2: Run to see them fail.**
- [ ] **Step 3: Implement the components, the footer line, the book page and the card.**
- [ ] **Step 4: Add `:buy_links` to every card query listed above,** then run `bin/rails test test/controllers test/components test/integration test/lib/books` → PASS. A failure saying "buy_links not preloaded" names a query still missing it.
- [ ] **Step 5: Write the Playwright spec** `e2e/tests/books/buy-links.spec.ts` (run `bin/rails books:buy_links:backfill` against the dev DB first; it makes no API calls): `/book/war-and-peace` shows `getByTestId('buy-links-box')` with a link whose `href` matches `/^https:\/\/www\.amazon\.com\/dp\/[A-Z0-9]+\?tag=/` and `rel` containing `sponsored`; the homepage's first card with a buy line has an Amazon link of the same shape; the footer contains "As an Amazon Associate we earn from qualifying purchases."
- [ ] **Step 6: Run it** (`yarn build:all`, `bin/rails server`, confirm port 3000 is this worktree's per AGENTS.md, then `yarn test:e2e e2e/tests/books/buy-links.spec.ts`) → PASS.
- [ ] **Step 7: Commit** (`feat(buy-links): buy box on the book page, buy line on cards, disclosure`).

---

### Task 9: Admin view, pin and hide

**Files:**
- Create: `web-app/app/controllers/admin/books/buy_links_controller.rb`, `web-app/app/views/admin/books/books/_buy_links.html.erb`
- Modify: `web-app/config/routes.rb` (inside the `admin_books` namespace: `resources :buy_links, only: [:update]`), `web-app/app/views/admin/books/books/show.html.erb` (a "Buy links" card after "Editions")
- Test: `web-app/test/controllers/admin/books/buy_links_controller_test.rb`

**Interfaces:**
- Consumes: `BuyLink`, `Books::BookshopCheckJob` (Task 5).
- Produces: `PATCH /admin/books/buy_links/:id` with `buy_link[pinned_code]` (blank clears the pin) and/or `buy_link[hidden]`. Pinning sets `status = :available`; clearing a bookshop_org pin sets `checked_at = nil` so it is re-checked. Same authorization as the neighbouring admin books controllers (`Admin::Books::BaseController`, write access). Redirects to the admin book page with a notice.

The card lists, per store: store name, `effective_code` (linked to `url`), the variant edition (linked to its admin page), status, `checked_at`, legacy code, pinned and hidden flags, and a small form to pin a code, clear the pin, and toggle hidden. A store with no row shows "No link".

- [ ] **Step 1: Write the failing controller tests:** admin pins a bookshop code → row has `pinned_code`, status available, redirect; clearing it → `pinned_code` nil and `checked_at` nil; hide toggles `hidden`; a non-admin gets the same response the other admin books controllers give; the admin book show page returns 200 with and without rows.
- [ ] **Step 2: Run to see them fail.**
- [ ] **Step 3: Implement the controller, route and partial.**
- [ ] **Step 4: Run to see them pass.**
- [ ] **Step 5: Commit** (`feat(buy-links): admin view, pin and hide`).

---

### Task 10: Docs and launch steps

**Files:**
- Create: `docs/features/affiliate-buy-links.md`
- Modify: `docs/launch-todo.md`, `docs/features/amazon-creators-api.md`

- [ ] **Step 1: Write the feature doc:** what the table holds, the edition rule, the Bookshop.org candidate order and how a check is decided (200 on a `/p/` page, 404, anything else retried), the two schedulers and their switches (`BOOKS_AMAZON_REFRESH_ENABLED`, `BOOKS_BOOKSHOP_CHECKS_ENABLED`, `AMAZON_REQUESTS_PER_SECOND`, `config.x.buy_links`), the per-book lock, the admin pin and hide, and how to add a store (a class in `app/lib/buy_links/stores/`, an enum value, a URL template).
- [ ] **Step 2: Add the launch-todo steps** in section 4 (before cutover), in order: run `books:buy_links:import_legacy_bookshop[dry_run]` then `[apply]` (before the legacy database goes offline); run `books:buy_links:backfill`; set `BOOKS_BOOKSHOP_CHECKS_ENABLED=1`; set `BOOKS_AMAZON_FIRST_PASS_CUTOFF` to the deploy time (ISO 8601) and `BOOKS_AMAZON_REFRESH_ENABLED=1`; before the hostname switch, confirm a ranked book page shows both buttons and a card shows the line. Note that each is safe to re-run.
- [ ] **Step 3: Update `amazon-creators-api.md`:** every call now passes through `Services::Amazon::RateLimit`; the refresher and its capsule are new entry points; book-level Amazon `ExternalLink`s are no longer created.
- [ ] **Step 4: Full verification:** `bin/rails test` (no new warning lines), `REDIS_URL=redis://localhost:6390/0 bin/rails test test/lib test/sidekiq`, `bundle exec standardrb`, `CI=1 bin/rails zeitwerk:check` → all PASS.
- [ ] **Step 5: Commit** (`docs(buy-links): feature doc, launch steps, Creators API entry points`).

---

**Not in this plan (spec section 7 leaves it to the builder):** the `default_edition` sort fix in `edition_migrator.rb` stays a separate small change; removing the existing 36,302 book-level Amazon `ExternalLink` rows is a later cleanup.
