# List Audits Paging Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Books admin List Audits page (`/admin/list_audits`) pages through every audit, 50 per page, instead of showing only the 50 most recent.

**Architecture:** Swap the controller's `.limit(RECENT)` for `pagy`, add an `id` tiebreak to the order, and render `@pagy.series_nav` under the table — the same pattern as `Admin::Books::GoodreadsImportsController#index` and its view.

**Tech Stack:** Rails 8, pagy 43.8.8, ERB + daisyUI 5, Minitest integration tests, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-03-list-audits-paging-design.md`

## Global Constraints

- Worktree: `/home/shane/dev/the-greatest/.claude/worktrees/list-audits-paging`, branch `worktree-list-audits-paging`. Rails/yarn commands run from its `web-app/`. Never commit to `main`; do not push. Every commit message ends with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- The five gitignored setup files are already in place (copied 2026-12-03). `app/assets/builds/` is not: run `yarn build:all` once before the first `bin/rails test`, or every layout render fails with "asset not found".
- 50 per page. Order `started_at: :desc, id: :desc`. Paging is by `?page=N` (pagy default; no path-based paging).
- No filters, search or sort controls (spec non-goals). The four counts, Copy prompt, the table's columns and the Release action stay as they are.
- Lint is `bundle exec standardrb`. Controller tests assert behaviour (status, assigns), never copy or markup.

## Review Focus

1. **Audits sharing a `started_at` across the page boundary** — every audit appears exactly once over pages 1 and 2. Pinned in Task 1 (`index pages every audit exactly once`), which creates 55 audits with an identical `started_at`.
2. **A page past the end (`?page=999`)** — 200 with an empty table and no "No audits yet." claim. Pinned in Task 1 (`index past the last page`).
3. **A junk page param (`?page=abc`, `?page=0`)** — pagy coerces to page 1, so 200 with page 1. Pinned in Task 1 (`index treats a junk page as page 1`).
4. **Releasing a stuck audit from page 2** — lands back on page 2, not page 1. Pinned in Task 1 (`release returns to the page it was made from`).
5. **Music/games audits** — still excluded from the count and the pages. Already guaranteed by `books_audits`; the exactly-once test compares against the Books-scoped ids, so a scope regression fails it.

---

### Task 1: Page the audits table

**Files:**
- Modify: `web-app/app/controllers/admin/books/list_audits_controller.rb:4-9`
- Modify: `web-app/app/views/admin/books/list_audits/index.html.erb:33-88` (the "Most recent audits" card)
- Modify: `docs/features/list-audits.md:77` ("the recent audits" → every audit, 50 per page, newest first)
- Test: `web-app/test/controllers/admin/books/list_audits_controller_test.rb`

**Interfaces:**
- Produces: `Admin::Books::ListAuditsController::PER_PAGE = 50`; view assigns `@pagy` (Pagy::Offset) and `@audits` (relation, `includes(:list, :user)`). `RECENT` is removed.
- Produces for Task 2: the pagy nav renders as `nav.pagy` with an `a[href*="page=2"]` when there are more than 50 audits; rows keep `data-testid="audit-row"`.

- [ ] **Step 1: Write the failing tests** (add to the existing class; reuse its `setup` and `open_audit_for`)

```ruby
def books_audit_ids
  ListAudit.joins(:list).where(lists: {type: "Books::List"}).pluck(:id)
end

def finished_audits(count, started_at:)
  count.times.map do
    ListAudit.create!(list: @list, user: @regular_user, status: :finished, verdict: :verified,
      started_at: started_at, finished_at: started_at + 1.minute)
  end
end

test "index pages every audit exactly once" do
  finished_audits(55, started_at: 1.hour.ago)   # one shared started_at, plus the fixture's = 56
  sign_in_as(@admin_user, stub_auth: true)

  get admin_books_list_audits_path
  first = @controller.view_assigns["audits"].map(&:id)
  pagy = @controller.view_assigns["pagy"]
  get admin_books_list_audits_path(page: 2)
  second = @controller.view_assigns["audits"].map(&:id)

  assert_equal [50, 6, 56, 2], [first.size, second.size, pagy.count, pagy.pages]
  assert_empty first & second
  assert_equal books_audit_ids.sort, (first + second).sort
  assert_equal list_audits(:books_verified_audit).id, second.last   # oldest started_at is last
  assert_equal first.sort.reverse, first                            # same started_at → id desc
end

test "index past the last page renders an empty page" do
  sign_in_as(@admin_user, stub_auth: true)
  get admin_books_list_audits_path(page: 999)
  assert_response :success
  assert_empty @controller.view_assigns["audits"]
end

test "index treats a junk page as page 1" do
  sign_in_as(@admin_user, stub_auth: true)
  ["abc", "0"].each do |junk|
    get admin_books_list_audits_path(page: junk)
    assert_response :success
    assert_equal 1, @controller.view_assigns["pagy"].page
  end
end

test "release returns to the page it was made from" do
  audit = open_audit_for(@regular_user)
  sign_in_as(@admin_user, stub_auth: true)
  post release_admin_books_list_audit_path(audit),
    headers: {"HTTP_REFERER" => admin_books_list_audits_url(page: 2)}
  assert_redirected_to admin_books_list_audits_url(page: 2)
end
```

- [ ] **Step 2: Run them to verify the paging tests fail**

Run (from `web-app/`): `bin/rails test test/controllers/admin/books/list_audits_controller_test.rb`
Expected: `index pages every audit exactly once`, `index past the last page…` and `index treats a junk page…` FAIL or ERROR (`view_assigns["pagy"]` is nil; page 1 has 50 rows but page 2 repeats them). `release returns to the page…` already PASSES — it pins existing behaviour; that is expected.

- [ ] **Step 3: Implement the controller change**

In `index`: `@pagy, @audits = pagy(books_audits.includes(:list, :user).order(started_at: :desc, id: :desc), limit: PER_PAGE)`. Replace `RECENT = 50` with `PER_PAGE = 50`.

- [ ] **Step 4: Implement the view change**

- Heading: "Most recent audits" → "Audits" with the total, `number_with_delimiter(@pagy.count)`, beside it (e.g. a `badge badge-ghost`; styling is the builder's call).
- Empty states: `@pagy.count.zero?` → the existing "No audits yet."; otherwise, when `@audits` is empty (a page past the end), "No audits on this page." in the same `text-base-content/70` style.
- Under the table, inside the card body: `<% if @pagy.pages > 1 %><div class="mt-4 flex justify-center"><%== @pagy.series_nav %></div><% end %>` — the markup `app/views/admin/books/goodreads_imports/index.html.erb:75-76` uses.

- [ ] **Step 5: Update the feature doc**

`docs/features/list-audits.md:77`: replace "the recent audits" with "every audit, newest first, 50 per page".

- [ ] **Step 6: Run the tests and lint**

Run (from `web-app/`): `bin/rails test test/controllers/admin/books/list_audits_controller_test.rb` → all PASS, no new warning lines.
Then `bin/rails test` → 0 failures, 0 errors. Then `bundle exec standardrb` → no offences.

- [ ] **Step 7: Commit**

```bash
git add web-app/app/controllers/admin/books/list_audits_controller.rb \
  web-app/app/views/admin/books/list_audits/index.html.erb \
  web-app/test/controllers/admin/books/list_audits_controller_test.rb \
  docs/features/list-audits.md
git commit -m "Books: page through every list audit, 50 at a time"
```

---

### Task 2: E2E — the audits page pages

**Files:**
- Modify: `web-app/e2e/tests/books/admin/list-audits.spec.ts`

**Interfaces:**
- Consumes from Task 1: `nav.pagy a[href*="page=2"]` and `data-testid="audit-row"`.

The spec file is read-only against the shared development database and must stay that way: no seeding audits (they would skew the counts at the top of the real page).

- [ ] **Step 1: Add the test** inside the existing `test.describe`

```ts
test("the queue page lists audits and pages through them", async ({ page }) => {
  await page.goto("/admin/list_audits");
  await expect(page.getByTestId("audit-row").first()).toBeVisible();

  const pageTwo = page.locator('nav.pagy a[href*="page=2"]').first();
  test.skip((await pageTwo.count()) === 0, "one page of audits in this database (dev holds 48 until a refresh)");

  await pageTwo.click();
  await expect(page).toHaveURL(/[?&]page=2\b/);
  await expect(page.getByTestId("audit-row").first()).toBeVisible();
});
```

- [ ] **Step 2: Confirm port 3000 is free or this worktree's**

```bash
pid=$(ss -ltnpH 'sport = :3000' | grep -oP 'pid=\K[0-9]+' | head -1)
[ -n "$pid" ] && readlink /proc/$pid/cwd || echo "port 3000 is free"
```
Expected: "port 3000 is free", or a path inside this worktree. Any other checkout: stop and tell Shane. Do not kill it and do not use another port.

- [ ] **Step 3: Start the server** (from `web-app/`, after `yarn build:all`): `setsid bin/rails server -p 3000 </dev/null &`. Not `bin/dev`.

- [ ] **Step 4: Run the spec**

Run (from `web-app/`): `yarn test:e2e e2e/tests/books/admin/list-audits.spec.ts`
Expected: the two existing tests PASS; the new one PASSES (or SKIPS with the one-page reason while dev holds ≤ 50 audits — report which).

- [ ] **Step 5: Stop the server you started, then commit**

```bash
git add web-app/e2e/tests/books/admin/list-audits.spec.ts
git commit -m "E2E: page through the books list audits page"
```
