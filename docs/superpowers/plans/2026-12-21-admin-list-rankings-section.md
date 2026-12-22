# Admin List Rankings Section Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a "Rankings" card to the shared admin list show page that lists every global ranking configuration the list is on, says whether the list is counted, counts member-owned placements, and lets a writer remove the list from a global ranking in place.

**Architecture:** A new ViewComponent (`Admin::Lists::RankingsComponent`) owns the rows, ordering and labels, and renders inside a Turbo Frame `list_ranked_lists`. The list show page lazy-loads that frame from a new list-scoped action `Admin::RankedListsController#for_list`. Remove reuses `#destroy`; a `return_to=list` param makes it redraw the list frame instead of the ranking configuration page's table.

**Tech Stack:** Rails 8, ViewComponent, Turbo Frames/Streams, DaisyUI 5, Minitest + fixtures, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-20-admin-list-rankings-section-design.md`

## Global Constraints

- All Rails/yarn commands run from `web-app/` in this worktree: `/home/shane/dev/the-greatest/.claude/worktrees/list-rankings-section/web-app`.
- Generate the component with `bin/rails generate view_component:component Admin::Lists::Rankings list` (not by hand).
- Member-owned rankings (`global: false`) never get a row or a Remove button: only the count "Also in N member rankings".
- Not-counted line copy: `Not counted: this list is <status>, not active.` — shown when `list.status != "active"`.
- Empty state copy: `Not on any ranking` (shown when there are no global placements; the member count line still shows if N > 0).
- Order: default primary first, then rankings with a `year` newest first, then the rest by name.
- Kind label precedence: `Main` (`default_primary?`) → `Archived` (`archived?`) → the year as a string (`year.present?`) → `Global`.
- Weight: `number_with_precision(weight, precision: 2)`, or `-` when nil.
- Remove button only when `helpers.current_user_can_write?`; confirm text `Remove this list from <ranking name>?`.
- DaisyUI 5 only: none of the ten removed v4 classes (AGENTS.md). Links inside the frame that leave the page carry `data: {turbo_frame: "_top"}`.
- Destroy does not trigger a ranking refresh (unchanged behaviour).
- Lint with `bundle exec standardrb`; no brakeman.

## Review Focus

1. **Remove on a ranking whose admin page has no route** (e.g. `Books::Authors::RankingConfiguration` gets placements only via other paths): `Admin::DomainRouting.ranking_configuration_config` may return nil or a nil path. Expect the name to render as plain text, not raise. Pinned by a component test in Task 1.
2. **A viewer-only domain user opening the list page:** the frame loads (read access) but shows no Remove buttons. Pinned in Task 2 (for_list success for a books viewer) and Task 1 (no Remove when the helper says false).
3. **A user with only a music role loading a books list's frame:** denied (redirect), not leaked. Pinned in Task 2.
4. **Removing the last global placement while member placements remain:** the frame redraws to the empty state *and* still shows the member count. Pinned in Task 1 (empty rows + member count both rendered).
5. **The old ranking-config page's destroy still works unchanged** when `return_to` is absent — existing tests "should destroy ranked_list and return turbo stream with 3 replacements" must stay green; do not edit them.

---

### Task 1: `Admin::Lists::RankingsComponent`

**Files:**
- Create (via generator): `web-app/app/components/admin/lists/rankings_component.rb`, `web-app/app/components/admin/lists/rankings_component.html.erb`, `web-app/test/components/admin/lists/rankings_component_test.rb`

**Interfaces:**
- Produces: `Admin::Lists::RankingsComponent.new(list: List)`
  - `#global_placements -> Array<RankedList>` (global only, `includes(:ranking_configuration)`, ordered per Global Constraints)
  - `#member_rankings_count -> Integer` (placements whose configuration has `global: false`)
  - `#not_counted? -> Boolean` (`!list.active?`)
  - `#kind_label(ranking_configuration) -> String`
  - `#ranking_path(ranking_configuration) -> String | nil` (`Admin::DomainRouting.ranking_configuration_config(rc)&.dig(:path)`)
  - Template root is `turbo_frame_tag "list_ranked_lists"` (frame id used by Task 2).
  - Each Remove is `button_to admin_ranked_list_path(placement), method: :delete, params: {return_to: "list"}, form: {data: {turbo_confirm: ...}}`.

- [ ] **Step 1: Generate the component**

Run: `bin/rails generate view_component:component Admin::Lists::Rankings list`
Expected: the three files above created.

- [ ] **Step 2: Write the failing tests** in `test/components/admin/lists/rankings_component_test.rb`

Setup: `list = lists(:books_list)` (already on `books_global` via fixture `books_ranked_list`). Add placements with `RankedList.create!` on `ranking_configurations(:books_year_2025)`, `ranking_configurations(:books_inherited)` (global, no year), and `ranking_configurations(:books_user)` (member-owned).

```ruby
test "global_placements puts Main first, then years newest first, then the rest by name, and leaves out member rankings" do
  # plus one more year ranking created in-test: Books::RankingConfiguration year 2024, global, not archived
  ids = component.global_placements.map(&:ranking_configuration_id)
  assert_equal [books_global.id, year_2025.id, year_2024.id, books_inherited.id], ids
end

test "member_rankings_count counts only member-owned placements" do
  assert_equal 1, component.member_rankings_count
end

test "kind_label is Main, the year, Archived, or Global" do
  assert_equal "Main", component.kind_label(books_global)
  assert_equal "2025", component.kind_label(year_2025)
  assert_equal "Global", component.kind_label(books_inherited)
  books_inherited.update!(archived: true)
  assert_equal "Archived", component.kind_label(books_inherited)
end

test "not_counted? is true unless the list is active" do
  list.update!(status: :approved)
  assert new_component(list).not_counted?
  list.update!(status: :active)
  assert_not new_component(list).not_counted?
end

test "ranking_path is nil for a configuration with no admin page" do
  Admin::DomainRouting.stubs(:ranking_configuration_config).returns(nil)
  assert_nil component.ranking_path(books_global)
end

test "with no global placements it renders the empty state and still the member count" do
  RankedList.where(list: list).joins(:ranking_configuration).where(ranking_configurations: {global: true}).delete_all
  render_inline(component)  # stub vc_test_controller.current_user_can_write? → true
  assert_text "Not on any ranking"
  assert_text "Also in 1 member ranking"
end

test "renders no Remove button when the user cannot write" do
  # stub current_user_can_write? → false on the test controller's helpers
  render_inline(component)
  assert_no_button "Remove"
end
```

(Two render tests are the only copy assertions; they pin Review Focus 2 and 4. Stub the helper with `vc_test_controller.stubs(:current_user_can_write?)` and expose it via `helper_method` if the test controller lacks it; if `vc_test_controller` doesn't respond, `Admin::Lists::RankingsComponent.any_instance.stubs(:can_remove?)` against a private wrapper is acceptable — pick whichever works and keep it to these two tests.)

- [ ] **Step 3: Run tests to verify they fail**

Run: `bin/rails test test/components/admin/lists/rankings_component_test.rb`
Expected: FAIL (`NoMethodError` for `global_placements` etc.)

- [ ] **Step 4: Implement the component and template**

Template: a list (`table table-sm`) with columns Ranking (link via `ranking_path` with `data: {turbo_frame: "_top"}`, plain text when nil), Kind (`badge`), Weight, and Remove (`btn btn-xs btn-error btn-outline`). Not-counted line above the table as a `alert alert-warning` (or `text-warning` line) when `not_counted?`. Member count line below: `"Also in #{pluralize(n, "member ranking")}"` when n > 0. Empty state when `global_placements.empty?`.

- [ ] **Step 5: Run tests to verify they pass**

Run: `bin/rails test test/components/admin/lists/rankings_component_test.rb`
Expected: PASS

- [ ] **Step 6: Lint and commit**

```bash
bundle exec standardrb app/components/admin/lists/rankings_component.rb test/components/admin/lists/rankings_component_test.rb
git add app/components/admin/lists/rankings_component* test/components/admin/lists/rankings_component_test.rb
git commit -m "Admin list page: Rankings component"
```

---

### Task 2: List-scoped load, list-aware destroy, and the card on the show page

**Files:**
- Modify: `web-app/config/routes.rb` (inside `scope "list/:list_id", as: "list"`, ~line 1785)
- Modify: `web-app/app/controllers/admin/ranked_lists_controller.rb`
- Modify: `web-app/app/components/admin/lists/show_component.html.erb` (new card directly after the Penalties card, ~line 337)
- Modify: `docs/features/domain-scoped-authorization.md:55`
- Test: `web-app/test/controllers/admin/ranked_lists_controller_test.rb`

**Interfaces:**
- Consumes: `Admin::Lists::RankingsComponent.new(list:)` and frame id `list_ranked_lists` (Task 1).
- Produces: route `get "ranked_lists", to: "ranked_lists#for_list", as: :ranked_lists` → `admin_list_ranked_lists_path(list)`; `DELETE admin_ranked_list_path(rl, return_to: "list")`.

- [ ] **Step 1: Write the failing controller tests** (new tests in the existing file; books host for these: `host! Rails.application.config.domains[:books]`)

```ruby
test "for_list renders the list's rankings frame for an admin" do
  get admin_list_ranked_lists_path(lists(:books_list))
  assert_response :success
end

test "for_list has no frame-trapped links" do
  host! Rails.application.config.domains[:books]
  assert_no_frame_trapped_links admin_list_ranked_lists_path(lists(:books_list))
end

test "for_list allows a books viewer" do
  @regular_user.domain_roles.create!(domain: :books, permission_level: :viewer)
  sign_in_as(@regular_user, stub_auth: true)
  get admin_list_ranked_lists_path(lists(:books_list))
  assert_response :success
end

test "for_list denies a user with only a music role on a books list" do
  @regular_user.domain_roles.create!(domain: :music, permission_level: :editor)
  sign_in_as(@regular_user, stub_auth: true)
  get admin_list_ranked_lists_path(lists(:books_list))
  assert_response :redirect
end

test "destroy with return_to=list redraws the list's frame" do
  ranked_list = ranked_lists(:books_ranked_list)
  assert_difference "RankedList.count", -1 do
    delete admin_ranked_list_path(ranked_list, return_to: "list"), as: :turbo_stream
  end
  assert_response :success
  assert_turbo_stream action: :replace, target: "flash"
  assert_turbo_stream action: :replace, target: "list_ranked_lists"
end

test "destroy with return_to=list as HTML redirects to the list's admin page" do
  ranked_list = ranked_lists(:books_ranked_list)
  delete admin_ranked_list_path(ranked_list, return_to: "list")
  assert_redirected_to admin_books_list_path(lists(:books_list))
end
```

- [ ] **Step 2: Run them to verify they fail**

Run: `bin/rails test test/controllers/admin/ranked_lists_controller_test.rb`
Expected: the six new tests FAIL (`undefined method admin_list_ranked_lists_path`); existing tests pass.

- [ ] **Step 3: Add the route** inside the `scope "list/:list_id", as: "list"` block:
`get "ranked_lists", to: "ranked_lists#for_list", as: :ranked_lists`

- [ ] **Step 4: Controller changes in `Admin::RankedListsController`**

- `before_action :set_list, only: [:for_list]`; `set_list` is `@list = List.find(params[:list_id])`.
- `def for_list` → `render Admin::Lists::RankingsComponent.new(list: @list), layout: false`.
- `domain_for_auth`: when `params[:list_id].present?`, return `Admin::DomainRouting.domain_for(list)&.to_s` for `List.find_by(id: params[:list_id])` (nil when not found); otherwise the current ranking-configuration logic.
- `destroy`: capture `list = @ranked_list.list` before `destroy!`. When `params[:return_to] == "list"`: turbo_stream replaces `"flash"` (same partial and notice as today) and `"list_ranked_lists"` with `Admin::Lists::RankingsComponent.new(list: list)`; HTML redirects to `Admin::DomainRouting.list_config(list)&.dig(:path) || music_root_path` with the same notice. Otherwise the existing branches, unchanged.

- [ ] **Step 5: Add the card to `show_component.html.erb`** after the Penalties card, same card markup: heading `Rankings` (no count badge — it would go stale after an in-place Remove), body `helpers.turbo_frame_tag "list_ranked_lists", loading: :lazy, src: helpers.admin_list_ranked_lists_path(list)` with the same spinner placeholder the Penalties frame uses.

- [ ] **Step 6: Run the tests**

Run: `bin/rails test test/controllers/admin/ranked_lists_controller_test.rb test/components/admin/lists/`
Expected: PASS, including the unchanged "3 replacements" destroy test.

- [ ] **Step 7: Update `docs/features/domain-scoped-authorization.md:55`**: add that `Admin::RankedListsController#for_list` derives the domain from the list (`params[:list_id]`) rather than the ranking configuration.

- [ ] **Step 8: Full suite, lint, commit**

Run: `bin/rails test` and `bundle exec standardrb` — expected: green, no new warning lines.

```bash
git add config/routes.rb app/controllers/admin/ranked_lists_controller.rb app/components/admin/lists/show_component.html.erb test/controllers/admin/ranked_lists_controller_test.rb ../docs/features/domain-scoped-authorization.md
git commit -m "Admin list page: Rankings card, list-scoped load and in-place Remove"
```

---

### Task 3: Playwright E2E

**Files:**
- Modify: `web-app/e2e/tests/books/admin/lists.spec.ts` (new test in the existing describe)

**Interfaces:**
- Consumes: the card from Task 2; books create form field `books_list[covered_year]`; dev has global year rankings for 1970–2026, so creating a list with covered year 2020 places it on the 2020 ranking (`Services::Lists::PlaceByYear`).

- [ ] **Step 1: Write the test** `"shows a list's rankings and removes it from one"`:
create a list named `E2E Rankings List ${Date.now()}` with covered year `2020`; on the show page expect the Rankings card to show a row with kind `2020` and the text `Not counted: this list is unapproved, not active.`; accept the dialog, click `Remove`; expect `Not on any ranking`; in a `finally`, delete the list (same pattern as the existing "deletes a list" test).

- [ ] **Step 2: Confirm port 3000 is this worktree's** (AGENTS.md snippet). If another checkout holds it, stop and tell the user. Otherwise `yarn build:all` then `bin/rails server` in the background.

- [ ] **Step 3: Run it**

Run: `yarn test:e2e e2e/tests/books/admin/lists.spec.ts`
Expected: PASS.

- [ ] **Step 4: Commit**

```bash
git add e2e/tests/books/admin/lists.spec.ts
git commit -m "E2E: admin list Rankings card"
```
