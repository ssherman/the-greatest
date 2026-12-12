# Profile canon progress card Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A "Greatest books read" card on the books reader profile showing how many of the top 100, 250 and 500 ranked books the reader has read, a percentile against other readers, and a badge for a fully read tier.

**Architecture:** A new service, `Services::Books::Profiles::CanonProgress`, counts the reader's Read list against the default primary books ranking, live on every load. It reads percentiles off a histogram of every comparison reader's counts, cached for an hour. `Build` gains a `canon_progress` field, gated for the public audience by a new `show_canon_progress` switch. A new ViewComponent renders it in the dashboard's two-column area.

**Tech Stack:** Rails 8, PostgreSQL, Minitest + fixtures + Mocha, ViewComponent, daisyUI 5 / Tailwind 4, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-12-profile-canon-progress-design.md`

## Global Constraints

- Work in a worktree created with the `EnterWorktree` tool; never commit to `main`.
- Run Rails/yarn commands from `web-app/`. Lint with `bundle exec standardrb`, never `bin/rubocop`. Do not run brakeman.
- Tiers are exactly `[100, 250, 500]` of `::Books::RankingConfiguration.default_primary`. No top 1,000.
- Comparison group: readers whose books Read list (`Books::UserList`, `list_type: :read`) has at least **10** `Books::Book` items.
- Percentile = share of the comparison group with **strictly fewer** books read in the tier, ×100, rounded **down**, capped at **99**.
- Percentile histogram cached in `Rails.cache` for **1 hour**, keyed on the ranking configuration id. The reader's own counts are never cached.
- No "next up" suggestion, no awards table, no custom rankings, no leaderboard.
- New public switch `show_canon_progress`, boolean, `default: false, null: false`. Run annotaterb (the migration does it). Never set `ANNOTATERB_SKIP_ON_DB_TASKS`.
- Generate the migration and the component with Rails generators (`bin/rails generate migration`, `bin/rails generate view_component:component`).
- daisyUI 5 classes only (see AGENTS.md list of removed v4 classes). The badge must carry text, not colour alone (the owner is colour blind).
- Controller tests assert behaviour (status, presence of a `data-testid`), never copy or CSS.

## Review Focus

1. **Comparison readers who have read none of a tier** must still count in the percentile's denominator. A query that inner-joins on ranked books silently drops them and inflates every percentile. (Task 1 test.)
2. **A ranking with fewer ranked books than a tier** (dev/test databases, a fresh primary ranking) must not show "of 500" with 120 books in it. A tier appears only when the ranking has at least that many ranked books, and no qualifying tier means no card. (Task 1 test.)
3. **The reader's own count after marking a book read** must update at once while the percentile still comes from the cache. A cache that stores per-reader results would show a stale count and a stale badge. (Task 1 test.)
4. **A public profile with the switch on but nothing read in any tier** shows no card and leaves no gap, matching the other sections. The owner instead sees zeroed bars. (Task 2 and Task 3 tests.)
5. **Edge percentiles:** a reader ahead of everyone must read 99%, never 100%. A reader at 0 has no percentile line, never "more than 0%". An empty comparison group gives no percentile and no error. (Task 1 test.)

---

### Task 1: CanonProgress service

**Files:**
- Create: `web-app/app/lib/services/books/profiles/canon_progress.rb`
- Test: `web-app/test/lib/services/books/profiles/canon_progress_test.rb`

**Interfaces:**
- Produces:
  ```ruby
  Services::Books::Profiles::CanonProgress
    TIERS = [100, 250, 500].freeze
    COMPARISON_MIN_BOOKS = 10
    CACHE_TTL = 1.hour
    Result = Struct.new(:success?, :data, :errors, keyword_init: true)
    Tier = Struct.new(:size, :read, :percentile, keyword_init: true) do
      def complete? = read == size
    end
    Data = Struct.new(:tiers, keyword_init: true) do
      def any_read? = tiers.any? { |tier| tier.read.positive? }
    end
    def self.call(user:, tiers: TIERS, min_books: COMPARISON_MIN_BOOKS) # => Result
  ```
  `data` is `nil` when there is no default primary ranking or no tier qualifies. Otherwise `tiers` holds one `Tier` per qualifying size, smallest first. `percentile` is an `Integer` 1..99 or `nil`. `tiers:` and `min_books:` exist so tests can use a handful of fixture books (there are only 7). Production callers pass neither.

- [ ] **Step 1: Write the failing tests**

  Setup: `@ranking = ranking_configurations(:books_global)`. Rank fixture books with `RankedItem.create!(ranking_configuration: @ranking, item: book, rank: n)`. Add books to Read lists with the `add_to(user, :read, book)` helper copied from `build_test.rb:188`. Wrap cache tests in the `with_memory_cache` helper from `build_test.rb:194`.

  `reader` is `users(:profile_reader)`. `others` are other fixture users, which are given Read lists of **unranked** fixture books where a test needs comparison readers at zero. Every call below passes `tiers:` and `min_books:` explicitly.

  ```ruby
  test "counts the reader's read books in each qualifying tier, smallest first"
    # rank b1..b4 as 1..4; reader reads b1, b3, b4
    assert_equal [[2, 1], [4, 3]], call(tiers: [2, 4]).tiers.map { |t| [t.size, t.read] }

  test "a tier larger than the ranking is dropped; no qualifying tier gives nil data"
    # rank 3 books
    assert_equal [2], call(tiers: [2, 4]).tiers.map(&:size)
    assert_nil call(tiers: [4])

  test "nil data when there is no default primary ranking"
    # @ranking.update_columns(primary: false)
    assert_nil call(tiers: [2])

  test "unranked items are ignored and the tier is the first N by rank"
    # rank b1 = 1, b2 = 2, b3 = nil; reader reads b3
    assert_equal 0, call(tiers: [2]).tiers.first.read

  test "complete? when every book in the tier is read"
    # rank b1, b2; reader reads both
    assert call(tiers: [2]).tiers.first.complete?

  test "percentile counts comparison readers who have read none of the tier"
    # rank b1, b2; reader reads b1; 4 others each read 1 unranked book; min_books: 1
    # group = 5, strictly fewer = 4 → 80
    assert_equal 80, call(tiers: [2], min_books: 1).tiers.first.percentile

  test "readers below min_books are not compared; an empty group gives no percentile"
    # same rows, min_books: 2 → nobody qualifies
    assert_nil call(tiers: [2], min_books: 2).tiers.first.percentile

  test "a reader ahead of the whole group reads 99, not 100"
    # rank b1, b2; reader reads b1 only (1 book, below min_books: 2, so not in the group);
    # 3 others each read 2 unranked books → all at 0 → raw 100
    assert_equal 99, call(tiers: [2], min_books: 2).tiers.first.percentile

  test "no percentile at 0 read, or when nobody in the group has fewer"
    # reader reads nothing ranked → nil; separately reader and every other read b1 → raw 0 → nil
    assert_nil call(tiers: [2], min_books: 1).tiers.first.percentile

  test "the histogram is cached; the reader's own count is not"
    # with_memory_cache: CanonProgress.any_instance.expects(:histogram).once.returns(real one built first)
    # or count the histogram SQL with ActiveSupport::Notifications; between two calls add b2 to reader's Read list
    assert_equal [1, 2], [first.tiers.first.read, second.tiers.first.read]
    assert_equal 1, histogram_queries
  ```

  `call(**opts)` is a private helper: `CanonProgress.call(user: reader, min_books: 1, **opts).data`. The cache test must not depend on retyping the cache key. If it stubs, it stubs the private `histogram` method named in Step 3. Otherwise it subscribes to `sql.active_record` and counts queries whose SQL contains `ROW_NUMBER`.

- [ ] **Step 2: Run the tests and confirm they fail**

  Run: `bin/rails test test/lib/services/books/profiles/canon_progress_test.rb`
  Expected: FAIL, `uninitialized constant Services::Books::Profiles::CanonProgress`.

- [ ] **Step 3: Implement `CanonProgress.call(user:, tiers:, min_books:) -> Result`**

  - Ranking: `::Books::RankingConfiguration.default_primary`. Tier book ids are the first `tiers.max` `RankedItem`s of that configuration with `rank` not null, ordered by `rank, item_id`. A tier qualifies when that list has at least `size` ids.
  - Own counts: one query. The reader's Read-list `Books::Book` item ids, intersected with the tier ids in Ruby (at most 500 ids).
  - Histogram (private method `histogram`): one SQL query over every Read list with at least `min_books` `Books::Book` items, giving each list's count in every tier. **LEFT JOIN** from the qualifying lists to the ranked tier ids, so lists with zero hits stay in. Rank by position (`ROW_NUMBER() OVER (ORDER BY rank, item_id)`), not by the raw `rank` value. Store as `{"total" => Integer, size => {count => readers}}` under the cache key `["books-profile-canon-histogram", ranking.id, tiers, min_books]` with `expires_in: CACHE_TTL`. Use `Rails.cache.fetch`.
  - Percentile: `below = histogram[size].sum { |count, n| count < read ? n : 0 }`. Then `pct = (below * 100 / total)` with integer floor, `pct = 99 if pct > 99`, and `nil` if `read.zero? || total.zero? || pct < 1`.
  - Class-header comment: why the histogram and not a per-reader table (the spec's approach 2, with the measured timings).

- [ ] **Step 4: Run the tests and confirm they pass**

  Run: `bin/rails test test/lib/services/books/profiles/canon_progress_test.rb`
  Expected: PASS, no warnings.

- [ ] **Step 5: Commit**

  ```bash
  git add app/lib/services/books/profiles/canon_progress.rb test/lib/services/books/profiles/canon_progress_test.rb
  git commit -m "Books profile: CanonProgress service for top-ranked books read"
  ```

### Task 2: Public switch and Build wiring

**Files:**
- Create: `web-app/db/migrate/<timestamp>_add_show_canon_progress_to_books_profiles.rb` (generator)
- Modify: `web-app/app/models/books/profile.rb` (`SECTIONS`, annotation)
- Modify: `web-app/test/fixtures/books/profiles.yml` (`public_profile` gets `show_canon_progress: true`, annotation)
- Modify: `web-app/app/views/books/my/profiles/settings.html.erb` (the `sections` hash)
- Modify: `web-app/app/lib/services/books/profiles/build.rb`
- Modify: `web-app/db/schema.rb`
- Test: `web-app/test/lib/services/books/profiles/build_test.rb`, `web-app/test/controllers/books/my/profiles_controller_test.rb`

**Interfaces:**
- Consumes: `CanonProgress.call(user:)` and `Data#any_read?` from Task 1.
- Produces: `Build::Data#canon_progress`, which is a `CanonProgress::Data` or `nil`. `Books::Profile::SECTIONS` gains `:canon_progress`, placed after `:goals`. `SETTINGS_PARAMS` and `SaveSettings`' hiding-purge rule pick it up from `SECTIONS` with no edit.

- [ ] **Step 1: Write the failing tests** (in `build_test.rb`, stubbing `CanonProgress.stubs(:call)` to return a `Result` with a built `Data`)

  ```ruby
  test "owner data carries canon progress, even with nothing read" do
    data = zeroed CanonProgress::Data (any_read? false)
    assert_same data, Build.call(user: @user, audience: :owner).data.canon_progress
  end

  test "public canon progress is never computed when its switch is off" do
    books_profiles(:public_profile).update!(show_canon_progress: false)
    CanonProgress.expects(:call).never
    assert_nil Build.call(user: @user, audience: :public, profile: books_profiles(:public_profile)).data.canon_progress
  end

  test "public canon progress with nothing read is nil" do
    stub a zeroed Data
    assert_nil Build.call(user: @user, audience: :public, profile: books_profiles(:public_profile)).data.canon_progress
  end
  ```

  Update the existing tests that enumerate sections. In the "every switch off" test, add `show_canon_progress: false` and change `[nil] * 9` to `[nil] * 10`. Add `show_canon_progress: true` to the "switched-on but empty" `update!`.

  In `my/profiles_controller_test.rb`, add a test next to the one at line 109. It posts `show_canon_progress: "1"` and asserts `profile.show_canon_progress`.

- [ ] **Step 2: Run the tests and confirm they fail**

  Run: `bin/rails test test/lib/services/books/profiles/build_test.rb test/controllers/books/my/profiles_controller_test.rb`
  Expected: FAIL, unknown attribute `show_canon_progress` / `canon_progress`.

- [ ] **Step 3: Implement**

  - Run `bin/rails generate migration AddShowCanonProgressToBooksProfiles show_canon_progress:boolean`, then set `default: false, null: false`. Run `bin/rails db:migrate`, which runs annotaterb. Check the annotation diff for another branch's columns (AGENTS.md).
  - Model: insert `canon_progress` in `SECTIONS` after `goals`. Fixture: `show_canon_progress: true` on `public_profile`.
  - Settings label: `show_canon_progress: ["Greatest books read", "How many of the top 100, 250 and 500 ranked books you have read, and how that compares with other readers."]`, after `show_goals`.
  - `Build::Data` gains `:canon_progress`. For the owner: `CanonProgress.call(user: @user).data`. For public: `section(:canon_progress) { CanonProgress.call(user: @user).data }&.then { |progress| progress if progress.any_read? }`.

- [ ] **Step 4: Run the tests and confirm they pass**

  Run: `bin/rails test test/lib/services/books/profiles/ test/models/books/profile_test.rb test/controllers/books/ test/lib/services/e2e/prepare_test.rb`
  Expected: PASS.

- [ ] **Step 5: Commit**

  ```bash
  git add db/migrate db/schema.rb app/models/books/profile.rb test/fixtures/books/profiles.yml \
    app/views/books/my/profiles/settings.html.erb app/lib/services/books/profiles/build.rb \
    test/lib/services/books/profiles/build_test.rb test/controllers/books/my/profiles_controller_test.rb
  git commit -m "Books profile: show_canon_progress switch and Build wiring"
  ```

### Task 3: Card component on the dashboard

**Files:**
- Create: `web-app/app/components/books/profiles/canon_progress_card_component.rb` + `.html.erb` (`bin/rails generate view_component:component Books::Profiles::CanonProgressCard progress audience`)
- Modify: `web-app/app/views/books/profiles/_dashboard.html.erb` (render after `GoalCardComponent`, before `TasteCardComponent`)
- Test: `web-app/test/components/books/profiles/canon_progress_card_component_test.rb`, `web-app/test/controllers/books/profiles_controller_test.rb`

**Interfaces:**
- Consumes: `Build::Data#canon_progress` (Task 2). `Tier#size`, `#read`, `#percentile` and `#complete?` (Task 1).
- Produces: `Books::Profiles::CanonProgressCardComponent.new(progress:, audience:)`. Test ids: the card is `profile-canon-progress`, each tier row is `canon-tier`, and the badge is `canon-tier-complete`.

- [ ] **Step 1: Write the failing tests**

  Component tests (`render_inline`):
  ```ruby
  test "renders one row per tier with a count and progress bar"            # 3 canon-tier rows
  test "a complete tier shows the badge instead of the percentile"          # canon-tier-complete present
  test "a tier with no percentile renders without one"                      # percentile nil → no error
  test "nil progress renders nothing for either audience"                  # render? false
  test "owner with nothing read sees the card with a link to the ranking"   # link to books_root_path
  test "public with nothing read renders nothing"                          # defensive; Build already nils it
  ```
  Controller test in `profiles_controller_test.rb`, following "a switched-off section's data is not in the response" (line 61): stub `Services::Books::Profiles::CanonProgress.stubs(:call)` with one read tier. The public page should carry `[data-testid=profile-canon-progress]` when `show_canon_progress` is on and lack it when off.

- [ ] **Step 2: Run the tests and confirm they fail**

  Run: `bin/rails test test/components/books/profiles/canon_progress_card_component_test.rb test/controllers/books/profiles_controller_test.rb`
  Expected: FAIL, uninitialized constant.

- [ ] **Step 3: Implement the component and place it in `_dashboard.html.erb`**

  Model the card on `taste_card_component.html.erb`: `card bg-base-100 border border-base-300 shadow-sm`, title "Greatest books read". Each row has a label ("Top 100"), a `<progress class="progress progress-primary">` with `max` = size and `value` = read and an `aria-label` of "N of size", the text "N of size", and then either the line "More than P% of readers" or, on `complete?`, a `badge` that says "Read them all" with an icon. `render?` is `progress.present? && (owner? || progress.any_read?)`. The owner zero state adds a `link_to "Browse the top books", helpers.books_root_path, class: "btn btn-sm btn-primary"`.

- [ ] **Step 4: Run the tests and confirm they pass**

  Run: `bin/rails test test/components/books/profiles/ test/controllers/books/`
  Expected: PASS. `assert_no_frame_trapped_links` tests still pass.

- [ ] **Step 5: Commit**

  ```bash
  git add app/components/books/profiles/canon_progress_card_component.* app/views/books/profiles/_dashboard.html.erb \
    test/components/books/profiles/canon_progress_card_component_test.rb test/controllers/books/profiles_controller_test.rb
  git commit -m "Books profile: Greatest books read card"
  ```

### Task 4: E2E, docs, full verification

**Files:**
- Modify: `web-app/e2e/tests/books/account/profile.spec.ts`
- Modify: `docs/features/reader-profile.md` (section list, sharing switches: now nine, empty-state rules, caching), plus its `docs/manifest.yml` summary if the summary names the sections

**Interfaces:**
- Consumes: the test ids from Task 3.

- [ ] **Step 1: Add the E2E test** to `profile.spec.ts`. On `/my/profile`, `profile-canon-progress` is visible with at least one `canon-tier` row. (The E2E account's read count is not fixed, so assert the structure, not the numbers.) In the sharing test, turn on "Greatest books read" in settings, alongside the switches it already turns on.

- [ ] **Step 2: Start the app and check that port 3000 is this worktree's** (AGENTS.md snippet), then run `yarn build:all`, `bin/rails server` in the background, and `yarn test:e2e e2e/tests/books/account/profile.spec.ts`.
  Expected: all profile tests pass. If port 3000 belongs to another checkout, stop and tell Shane.

- [ ] **Step 3: Update the docs.** Then run `bin/rails test test/lint/docs_manifest_test.rb`. Expected: PASS.

- [ ] **Step 4: Full verification**

  Run: `bin/rails test`, `bin/rails test:system`, `bundle exec standardrb`, `CI=1 bin/rails zeitwerk:check`
  Expected: all green, no new warning lines.

- [ ] **Step 5: Commit**

  ```bash
  git add e2e/tests/books/account/profile.spec.ts ../docs/features/reader-profile.md ../docs/manifest.yml
  git commit -m "Books profile: E2E and docs for the Greatest books read card"
  ```
