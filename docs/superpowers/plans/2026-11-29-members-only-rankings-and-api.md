# Members-only Custom Rankings and Rankings API — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Put building custom rankings behind membership (with an intro page for everyone else), and let members build and tune their rankings through the public API and MCP server.

**Architecture:** One rule in `RankingConfigurationPolicy` decides who may change a ranking; the web controllers and the new API controllers both ask it. The web gains a per-domain pitch partial and a read-only manage page. The API gains a `books:rankings:write` scope, nine `/api/v1/my/ranking_configurations` operations (MCP tools generated from `x-mcp`), penalty ids and per-list penalty tags, and opens the existing ranking-by-id reads to the caller's own and shared rankings.

**Tech Stack:** Rails 8.1, Pundit, Alba, openapi_first, `mcp` gem (tools from `config/api/v1/openapi.yaml`), Minitest + fixtures + Mocha, Playwright, DaisyUI 5 / Tailwind 4.

**Spec:** `docs/superpowers/specs/2026-11-29-members-only-rankings-and-api-design.md` — read it first; this plan argues from it.

**Shipping:** Part A (Tasks 1–5) is a complete, shippable change on its own. Part B (Tasks 6–12) needs Part A's policy. Ship as one PR, or merge Part A first and branch Part B **from main after that merge** — never stack Part B's PR on Part A's branch (see memory "stacked PRs merge into stale base").

## Global Constraints

- Run Rails/yarn commands from `web-app/`. Lint is `bundle exec standardrb` (not rubocop). Never run brakeman.
- Use Rails generators for new controllers/components where one applies; tests mirror namespaces.
- Every model constant inside `Api::V1::Books` is root-anchored (`::Books::RankingConfiguration`); inside `My::RankingConfigurations` use `::RankingConfigurations::Registry`.
- Every `authorize` against a ranking configuration passes `policy_class: RankingConfigurationPolicy`.
- Nothing new may be books-specific beyond what the registries scope per domain. Shared code reads the domain from `RankingConfigurations::Registry` / `Current.domain`; books copy lives in `books/` partials.
- MembershipGate key, verbatim: `custom_rankings: "Creating and changing your own rankings (viewing shared ones stays free)"`.
- Recalculation cap: **20 per user per rolling 24 hours, one counter shared by web and API**. A request while a run is in flight is rejected before it counts; create's automatic run never counts.
- Non-member copy, verbatim (one constant, reused): `"Become a member to keep tuning this ranking."`
- New scope, verbatim: name `books:rankings:write`, description `"Create, change, recalculate and delete your own book rankings"`, `writes: true`, `admin: false`, `implies: ["books:read"]`, `eligible: READER`.
- API `settings` and `penalties` are **changes on top of the starting point**, never a complete set.
- Every API response stays `no-store`; a ranking the caller cannot see is a 404, never a 403.
- DaisyUI 5 only (no `form-control`, `label-text`, `input-bordered`…). Turbo: `button_to` to `/membership` is a same-site GET link, so use `link_to`.
- Minitest 6: `assert_nil`, never `assert_equal nil`. A new warning line in `bin/rails test` is a regression.
- Before claiming done: `bin/rails test`, `bundle exec standardrb`, `CI=1 bin/rails zeitwerk:check`, and the E2E specs named in each task (check port 3000 belongs to this worktree first — AGENTS.md).

## Review Focus

1. **A non-member's PATCH that mixes details and settings** (web `update`, or `update_details` with smuggled settings/penalties) must change nothing — refused whole, not partly applied. Test in Task 2.
2. **A lapsed member** (`user_with_expired_membership`) must see the read-only page and still be able to un-share and delete. Test in Task 2.
3. **One refresh counter across web and API**: 20 spent on the web means the API refuses the 21st with 429, and vice versa. Test in Task 11.
4. **An agent sending one penalty on create** must get every other penalty at the official value, not switched off. Test in Task 9.
5. **Another member's private ranking id on any nested read** (`/ranking_configurations/{id}/books` etc.) must 404; a shared one must 200. Test in Task 8.

---

## Part A — Members-only on the web

### Task 1: Policy rule, gate key, shared refresh cap

**Files:**
- Modify: `web-app/app/policies/ranking_configuration_policy.rb`
- Modify: `web-app/app/lib/membership_gate.rb` (FEATURES)
- Create: `web-app/app/lib/ranking_configurations/refresh_cap.rb`
- Modify: `web-app/app/controllers/my/ranking_configurations_controller.rb` (rate_limit only)
- Test: `web-app/test/policies/ranking_configuration_policy_test.rb`, `web-app/test/lib/ranking_configurations/refresh_cap_test.rb`, `web-app/test/lib/membership_gate_test.rb` (if it pins the key list)

**Interfaces:**
- Produces: `RankingConfigurationPolicy#create?`/`new?` = signed in and `user.member?`; `#update?`/`edit?`/`manage_lists?`/`refresh?` = owner and member; new `#update_details?` = owner; `#index?`, `#show?`, `#destroy?`, `#state?` unchanged.
- Produces: `RankingConfigurations::RefreshCap` with `LIMIT = 20`, `WINDOW = 24.hours`, `SCOPE = "ranking-configurations"`, `NAME = "refresh"`, `.cache_key(user) -> String` (exactly Rails' `["rate-limit", SCOPE, NAME, user.id].join(":")`), `.remaining(user, store: Rails.application.config.x.rate_limit_store) -> Integer` (never below 0).

- [ ] **Step 1: Write the failing policy tests.** Replace the first test and extend the second:

```ruby
test "creating needs a signed-in member" do
  assert RankingConfigurationPolicy.new(users(:regular_user), RankingConfiguration).create?   # member
  refute RankingConfigurationPolicy.new(users(:books_viewer_user), RankingConfiguration).create?
  refute RankingConfigurationPolicy.new(users(:user_with_expired_membership), RankingConfiguration).create?
  refute RankingConfigurationPolicy.new(users(:agent_runner_service_account), RankingConfiguration).create?
  refute RankingConfigurationPolicy.new(nil, RankingConfiguration).create?
  assert RankingConfigurationPolicy.new(users(:books_viewer_user), RankingConfiguration).index?
end

test "a lapsed owner keeps show, destroy, state and update_details but loses tuning" do
  @owner.memberships.update_all(status: Membership.statuses[:canceled], current_period_end: 1.day.ago)
  [:show?, :destroy?, :state?, :update_details?].each { |a| assert RankingConfigurationPolicy.new(@owner.reload, @config).public_send(a), a }
  [:edit?, :update?, :refresh?, :manage_lists?].each { |a| refute RankingConfigurationPolicy.new(@owner, @config).public_send(a), a }
end
```

Add `:update_details?` to the owner-only loop in the existing "only the owner" test. Check fixture names before relying on them (`regular_user` holds `regular_user_monthly`; confirm `books_viewer_user` holds no granting membership).

- [ ] **Step 2: Run** `bin/rails test test/policies/ranking_configuration_policy_test.rb` — expect failures on `create?` and `update_details?`.
- [ ] **Step 3: Implement** the policy table, the gate key, and `RefreshCap`. Memoize `user.member?` per policy instance. Update the class comment (the "membership gate goes later" line becomes the rule).
- [ ] **Step 4: Write `RefreshCapTest`**: `cache_key(users(:regular_user))` equals `"rate-limit:ranking-configurations:refresh:#{id}"`; `remaining` is 20 on an empty store, 17 after three `store.increment(key, 1, expires_in: WINDOW)`, 0 (not negative) after 25. Use a `ActiveSupport::Cache::MemoryStore` passed as `store:`.
- [ ] **Step 5: Point the web `rate_limit`** at the cap: `to: RefreshCap::LIMIT, within: RefreshCap::WINDOW, scope: RefreshCap::SCOPE, name: RefreshCap::NAME`; delete `REFRESH_LIMIT`/`REFRESH_WINDOW` and read the limit from `RefreshCap::LIMIT` in the flash copy and any view (closes the parked "REFRESH_LIMIT read from the controller constant in the view" item). Update the existing controller test that spends 5 refreshes to spend 20.
- [ ] **Step 6: Run** the policy, cap and `test/controllers/my/` tests — all pass except the controller tests Task 2 rewrites (note which).
- [ ] **Step 7: Commit** `feat(rankings): members-only policy and a shared 20/day refresh cap`.

### Task 2: Web controllers honour the rule

**Files:**
- Modify: `web-app/app/controllers/my/ranking_configurations_controller.rb`
- Modify: `web-app/app/controllers/my/ranking_configurations/lists_controller.rb`
- Modify: `web-app/config/routes.rb` (one route)
- Test: `web-app/test/controllers/my/ranking_configurations_controller_test.rb`, `web-app/test/controllers/my/ranking_configurations/lists_controller_test.rb`

**Interfaces:**
- Consumes: Task 1 policy.
- Produces: route `patch "my/rankings/:id/details", to: "my/ranking_configurations#update_details", as: :details_my_ranking_configuration, constraints: {id: /\d+/}`; `My::RankingConfigurationsController::MEMBERS_ONLY_ALERT = "Become a member to keep tuning this ranking."`; ivars for Task 4 views: `@pitch` (Boolean, index), `@can_tune` (Boolean, index and show).

- [ ] **Step 1: Write failing controller tests** (assert behaviour only — status, redirect target, DB state; no copy or CSS):
  - `index` signed out → 200 (was a sign-in redirect), and no `a[href=?]` for `new_my_ranking_configuration_path`. (Hrefs are behaviour; wording is not.)
  - `index` as a non-member with no rankings → 200, link to `membership_path`, no link to `new_my_ranking_configuration_path`.
  - `index` as a member → link to `new_my_ranking_configuration_path`.
  - As a non-member owner (make `regular_user` lapsed as in Task 1): `get new`, `post create`, `get edit`, `patch update`, `post refresh`, and each lists action → redirect (`:see_other`) to `my_ranking_configurations_path` for `new`/`create` and to `my_ranking_configuration_path(config)` for the rest, with `flash[:alert] == MEMBERS_ONLY_ALERT`; no `RankingConfiguration`, `PenaltyApplication` or `RankedList` row changes (`assert_no_difference` + `reload` comparisons).
  - `patch details_my_ranking_configuration_path` as that lapsed owner with `{ranking_configuration: {user_shared: "0", name: "Renamed"}}` → shared false, name changed, `needs_refresh` unchanged.
  - The same request with an extra `exponent: "5"` and `penalties: {...}` → **nothing** changes (Review Focus 1); respond 422 or redirect with alert, builder's choice, but assert no change.
  - `update_details` on someone else's id → 404.
  - `delete` as the lapsed owner → destroyed.
  - Shared `/rc/<id>` for that lapsed owner's shared ranking still 200 anonymously (one assertion in the existing gating test file, `test/controllers/books/`).
- [ ] **Step 2: Run** them; expect failures.
- [ ] **Step 3: Implement.** `require_signed_in!` gains `except: :index`; `index` sets `@pitch = !current_user&.member? && owned.none?` and `@can_tune = current_user&.member?` (owned list empty when signed out). `rescue_from Pundit::NotAuthorizedError` in both controllers redirects with `MEMBERS_ONLY_ALERT`, status `:see_other` (a non-owner never reaches authorize: the owner-scoped lookup 404s first, so this refusal is always the membership one). `new`/`create` authorize before doing work. `update_details` authorizes `:update_details?`, permits only `:name, :description, :user_shared`, refuses the whole request if `params[:ranking_configuration]` carries any other key or `params[:penalties]` is present, then plain `update` (single-table write: controller code, per the original feature's convention; never `Save`, whose penalty sync would delete every penalty when given `{}`).
- [ ] **Step 4: Run** `bin/rails test test/controllers/my/ test/controllers/books/` — pass.
- [ ] **Step 5: Commit** `feat(rankings): non-members get read-only rankings and can still un-share`.

### Task 3: Intro page, read-only manage page, details form

**Files:**
- Create: `web-app/app/views/my/ranking_configurations/books/_pitch.html.erb`
- Create: `web-app/app/views/my/ranking_configurations/_pitch.html.erb` (dispatcher: renders `my/ranking_configurations/#{Current.domain}/pitch`)
- Create: `web-app/app/views/my/ranking_configurations/_details_form.html.erb`
- Modify: `web-app/app/views/my/ranking_configurations/index.html.erb`, `show.html.erb`, `_status.html.erb`
- Test: controller tests from Task 2 (hrefs), plus `test/lint/daisyui_v4_classes_test.rb` stays green

**Interfaces:**
- Consumes: `@pitch`, `@can_tune`, `details_my_ranking_configuration_path`, `MembershipGate.members_only?(:custom_rankings)`.

- [ ] **Step 1: Build the books pitch partial** after `app/views/recommendations/books/_pitch.html.erb`: heading "Build your own book ranking", the five "What you can change" bullets from spec §2, and either a "Become a member" `link_to membership_path` (signed in) or the sign-in button `onclick="login_modal.showModal()"` (signed out, same `data-testid="pitch-sign-in"` idea → use `data-testid="rankings-pitch-sign-in"`). Wording polish is the builder's; the bullet list and the two calls to action are fixed.
- [ ] **Step 2: `index`**: `@pitch` → render the pitch only. Non-member with rankings → pitch above the cards; cards keep Manage and View rankings; the header's New ranking button only when `@can_tune`.
- [ ] **Step 3: `show`**: when `!@can_tune`, hide Edit, Manage lists and the refresh button (in `_status`), show the members prompt (`MEMBERS_ONLY_ALERT` + link to `membership_path`) and `_details_form` (name, description, shared checkbox → `patch details_my_ranking_configuration_path`, `data: {turbo: false}` not needed — it is same-site). Delete stays.
- [ ] **Step 4: Run** `bin/rails test test/controllers/my/ test/lint/` — pass. Run `yarn build:all` and look at `/my/rankings` signed out, as the E2E user, and as the member on dev-new (via `bin/rails server`).
- [ ] **Step 5: Commit** `feat(rankings): intro page and read-only manage page for non-members`.

### Task 4: Links in

**Files:**
- Modify: `web-app/app/views/membership/_story_books.html.erb`
- Modify: `web-app/app/views/books/ranked_items/index.html.erb` (inside the `@show_hero` block)
- Test: `web-app/test/controllers/books/ranked_items_controller_test.rb` (one href assertion), `web-app/test/controllers/membership_controller_test.rb` (one href assertion)

- [ ] **Step 1: Failing tests**: the books root (`@show_hero` true) contains `a[href=?]`, `my_ranking_configurations_path`; `/membership` on the books host contains the same href.
- [ ] **Step 2: Implement**: one sentence on the story ("Members can also build their own rankings…", like the recommendations line), and a "Build your own ranking" link in the hero. The rankings page is edge-cached: the link must be identical for every visitor (no `current_user` branch).
- [ ] **Step 3: Run** those two test files — pass. **Step 4: Commit** `feat(rankings): link to custom rankings from the membership page and the rankings hero`.

### Task 5: E2E and docs for Part A

**Files:**
- Move: `web-app/e2e/tests/books/account/ranking-configurations.spec.ts` → `web-app/e2e/tests/books/member/ranking-configurations.spec.ts` (the `user` E2E account is never a member — `Services::E2e::Prepare` cancels its memberships)
- Create: `web-app/e2e/tests/books/account/ranking-configurations-pitch.spec.ts`
- Modify: `docs/features/user-ranking-configurations.md`

- [ ] **Step 1:** Move the owner-flow spec; update its budget comment to 20 refreshes/day.
- [ ] **Step 2:** New spec on the non-member account: `/my/rankings` shows a link to `/membership` and no "New ranking"; visiting `/my/rankings/new` lands back on `/my/rankings` with the members message visible. One signed-out test (new context without storage state — see memory "newContext inherits storageState": pass `storageState: { cookies: [], origins: [] }`) sees the sign-in button.
- [ ] **Step 3:** Confirm port 3000 is this worktree's, then `yarn test:e2e --project=books-member --project=books-account -g "ranking"` — pass.
- [ ] **Step 4:** Feature doc: add "Membership" (policy table, read-only behaviour, `update_details`), update "Refresh throttling" (20/day, `RefreshCap`, shared with the API), "Testing" (spec moved).
- [ ] **Step 5:** Full `bin/rails test`, `bundle exec standardrb`, `CI=1 bin/rails zeitwerk:check`. **Commit** `test(rankings): members-only E2E; docs`.

---

## Part B — The rankings API

### Task 6: `books:rankings:write` scope

**Files:**
- Modify: `web-app/app/lib/api/scopes.rb`, `web-app/app/lib/oauth/resources.rb`, `web-app/app/views/developers/show.html.erb`
- Modify: `web-app/test/fixtures/api_tokens.yml`, `web-app/test/support/api_token_secrets.rb`
- Test: `web-app/test/lib/api/scopes_test.rb`, `web-app/test/lib/oauth/resources_test.rb`, `web-app/test/controllers/developers/tokens_controller_test.rb`

**Interfaces:**
- Produces: scope `books:rankings:write` (Global Constraints values), inserted after `books:library:write`. Fixture `regular_user_rankings_token` with scopes `["books:read", "books:rankings:write"]` and secret `ApiTokenSecrets::RANKINGS`; reuse `regular_user_library_read_token` (`books:read`) as the read-only token in later tasks.

- [ ] **Step 1: Failing tests**: `Api::Scopes.eligible_for(users(:regular_user))` includes it, `users(:books_viewer_user)` does not; `Oauth::Resources.fetch("mcp").scopes(:books)` includes it; `grantable_scopes(member, mcp, :books, requested: ["books:rankings:write"])` also grants `books:read` (generalise the library-only rule in `grantable_scopes` to any non-read member scope of the domain — any `"#{domain}:"` scope other than `"#{domain}:read"`); the token form offers it unticked (`writes: true`).
- [ ] **Step 2: Run** — fail. **Step 3: Implement.** On `/developers` add `books:rankings:write` beside the library scopes in the three places they are named, plus one sentence that connections made before this change must be re-approved (disconnect and reconnect) to gain it.
- [ ] **Step 4: Run** the listed tests plus `test/integration/oauth/` and `test/controllers/oauth/` — pass (bump any pinned scope lists). **Step 5: Commit** `feat(api): books:rankings:write scope`.

### Task 7: Penalty ids and per-list penalty tags

**Files:**
- Modify: `web-app/app/lib/api/v1/books/penalty_resource.rb`, `list_resource.rb`
- Modify: `web-app/app/controllers/api/v1/books/base_controller.rb` (helper), `lists_controller.rb`, `penalties_controller.rb` if it shapes rows
- Modify: `web-app/config/api/v1/openapi.yaml` (Penalty schema `id`; List schema `penalty_tags`)
- Test: `web-app/test/controllers/api/v1/books/lists_controller_test.rb`, `penalties_controller_test.rb`

**Interfaces:**
- Produces: `PenaltyResource` first key `id` (Integer). `ListResource` attribute `penalty_tags` → `params.fetch(:penalty_tags)`, an array of `{id:, name:}` in name order. `Api::V1::Books::BaseController#penalty_tags_for(list_ids) -> Hash{Integer => Array<{id:, name:}>}` — one query over `ListPenalty` joined to `penalties`, every id present as a key (`[]` when untagged). Static tags only; dynamic penalties are never tags.

- [ ] **Step 1: Failing tests**: `list_penalties` rows carry `id`; `GET /api/v1/lists` rows and `GET /api/v1/lists/{id}` carry `penalty_tags` equal to the list's `ListPenalty` rows (create one on a fixture list); `penalties` on show is unchanged; a page of lists runs a constant number of queries regardless of page size (use `test/support/sql_capture.rb`'s `capture_sql` with per_page 1 vs 5). `assert_api_conform(status: 200)` on each.
- [ ] **Step 2: Run** — fail. **Step 3: Implement**; update the resource comment ("never ids" → why ids are now public). Add `penalty_tags` to the List schema's required keys in key order matching the resource.
- [ ] **Step 4: Run** the two test files plus `test/integration/api/v1/` — pass. **Step 5: Commit** `feat(api): penalty ids and per-list penalty tags`.

### Task 8: Ranking-by-id reads accept own and shared rankings

**Files:**
- Modify: `web-app/app/controllers/api/v1/books/base_controller.rb` (`ranking_configuration`), `ranking_configurations_controller.rb` (`show`)
- Modify: `web-app/config/api/v1/openapi.yaml` (descriptions of the ranking-id operations: "a global ranking, your own, or one shared by its owner")
- Test: `web-app/test/controllers/api/v1/books/ranking_configurations_controller_test.rb` and one nested read file (`books_controller_test.rb`)

**Interfaces:**
- Produces: `Api::V1::Books::BaseController#addressable_configurations -> ActiveRecord::Relation` = `::Books::RankingConfiguration.global.active` OR (`global: false` AND (`user_shared: true` OR `user_id: current_principal.user.id`)). `ranking_configuration` and `RankingConfigurationsController#show` find through it. `index` stays global-only.

- [ ] **Step 1: Failing tests** (Review Focus 5): with `ranking_configurations(:books_user)` (private, regular_user) and `:books_user_shared`: regular_user's token → 200 on both for `/ranking_configurations/{id}` and `/ranking_configurations/{id}/books`; another member's token (mint one for `editor_user`, a comped member) → 404 on the private one, 200 on the shared one; the index never lists either. A music user ranking id on the books host → 404.
- [ ] **Step 2: Run** — fail. **Step 3: Implement**; update the D3 comments to say what is addressable now.
- [ ] **Step 4: Run** `test/controllers/api/v1/books/` — pass. **Step 5: Commit** `feat(api): read results of your own and shared rankings`.

### Task 9: Services for API writes

**Files:**
- Create: `web-app/app/lib/services/ranking_configurations/penalty_changes.rb`, `remove_lists.rb`
- Modify: `web-app/app/lib/services/ranking_configurations/create.rb`
- Modify: `web-app/app/controllers/my/ranking_configurations/lists_controller.rb` (`destroy` uses `RemoveLists`)
- Test: `web-app/test/lib/services/ranking_configurations/{penalty_changes,remove_lists,create}_test.rb`

**Interfaces:**
- Produces: `Services::RankingConfigurations::PenaltyChanges.merge(base:, changes:) -> Hash{String => {"enabled" => Boolean, "value" => Integer}}` — `base` is `{penalty_id(Integer) => value}` of the penalties currently on; result is the **complete** map `Create`/`Save` already accept (every on penalty present; a change with `"enabled" => false` removes; a change with only `"value"` keeps it on with the new value; an id absent from `changes` keeps its base value). Pure function, no DB.
- Produces: `Services::RankingConfigurations::RemoveLists.call(config:, list_ids:) -> Result(success?: true, data: {removed: Integer}, errors: [])` — one `delete_all` on the config's `ranked_lists` for those ids, then `needs_refresh: true` when any were removed, in one transaction.
- Produces: `Create.call(..., exclude_list_ids: [], list_ids: [])` — `exclude_list_ids` (official start only) are left out of the seed insert; `list_ids` (scratch only) are inserted (active lists of the entry's kind only, like `AddLists`). Defaults keep the web form's behaviour identical.

- [ ] **Step 1: Failing tests**: `PenaltyChanges.merge(base: {1 => 30, 2 => 50}, changes: {"2" => {"enabled" => false}, "3" => {"enabled" => true, "value" => 10}})` == `{"1" => {"enabled" => true, "value" => 30}, "3" => {"enabled" => true, "value" => 10}}`; a value-only change on an off penalty turns it on. `RemoveLists` removes, sets `needs_refresh`, returns the count, ignores ids not on the config (returns 0, `needs_refresh` untouched). `Create` with `exclude_list_ids: [a]` seeds every official list but `a`; with `start: :scratch, list_ids: [b, inactive]` holds only `b`; with neither, today's behaviour (existing tests stay green). Review Focus 4: `Create` called with `PenaltyChanges.merge(base: official values, changes: {one id})` yields penalty rows equal to the official ones except that id.
- [ ] **Step 2: Run** — fail. **Step 3: Implement.** The web lists `destroy` keeps its 404 for a list not on the config, then calls `RemoveLists` with one id.
- [ ] **Step 4: Run** `test/lib/services/ranking_configurations/ test/controllers/my/` — pass. **Step 5: Commit** `feat(rankings): penalty-change merge, batch list removal, list choices on create`.

### Task 10: `/api/v1/my/ranking_configurations` — index, show, create, update, delete

**Files:**
- Create: `web-app/app/controllers/api/v1/books/my/ranking_configurations_controller.rb`
- Create: `web-app/app/lib/api/v1/books/my_ranking_configuration_resource.rb`
- Create: `web-app/app/controllers/concerns/api/rankings.rb` (shared by Tasks 10–11: owner lookup, policy check, body parsers)
- Modify: `web-app/config/routes.rb` (inside the existing `scope "my"` block), `web-app/config/initializers/api.rb`
- Test: `web-app/test/controllers/api/v1/books/my/ranking_configurations_controller_test.rb`

**Interfaces:**
- Consumes: Task 1 policy and `RefreshCap.remaining`, Task 6 scope, Task 9 services, `Services::RankingConfigurations::Save`, `Api::JsonBody#json_body`, `render_problem`, `render_page`, `text_param!`.
- Produces routes: `get/post "ranking_configurations"`, `get/patch/delete "ranking_configurations/:id"` (`constraints: {id: /\d+/}`), action names `index show create update destroy`; scopes `index/show: "books:read"`, writes `"books:rankings:write"`.
- Produces: `Api::Rankings#find_my_ranking!(id) -> config or nil` (renders 404 `"No ranking at that address"`; scoped to `current_principal.user.ranking_configurations` and the domain's registry types), `#authorize_ranking!(record, query) -> Boolean` (renders 403 `membership_required` with detail `MEMBERS_ONLY_ALERT` and returns false when the policy refuses).
- Produces: `MyRankingConfigurationResource` keys: `id, name, description, shared, kind, refresh_status, needs_refresh, last_refreshed_at, last_refresh_error, list_count, settings` (the six `RANKING_SETTINGS`), `url` (`/rc/<id>`), `api_url`, `books_api_url`, `lists_api_url`; `:full` trait adds `penalties` (the whole catalogue: `{id, name, category, enabled, value}`, value nil when off) and `refreshes_remaining`.
- Produces: `config.x.api.ranking_lists_batch_max = 1000`.

Request bodies (unknown keys → 422 naming them, wrong types / NUL → 400, the library controllers' order of refusals):
- create: `name` (required), `description`, `shared` (JSON boolean), `start` (`"official"` default | `"scratch"`), `settings` (object, keys ⊆ `RANKING_SETTINGS`), `penalties` (object keyed by penalty id string → `{enabled?, value?}`), `exclude_list_ids` (official only), `list_ids` (scratch only; the wrong one for the start is a 400). Penalty ids outside `Registry.penalties_for(entry)` → 422 naming them; list ids that are not active lists of the kind → 404 naming them; the 5-per-type cap → 422. Penalty base = official values (official) or `{}` (scratch). 201 with the full resource.
- update: any of `name, description, shared, settings, penalties`; empty body → 400. Penalty base = the config's current applications. Uses `Save`. 200 with the full resource.
- destroy: 200 with the resource as it was.

- [ ] **Step 1: Failing tests**, each with `assert_api_conform` where the request is valid: index lists only the caller's books rankings; show carries all penalties and `refreshes_remaining == 20`; another user's id → 404 on show/update/delete; create with `{name: "Only critics", exclude_list_ids: [id]}` → 201, the list absent, penalties equal the official ones, `refresh_status` queued, and `RefreshCap.remaining` still 20; create with one penalty change (Review Focus 4, end to end); scratch + `exclude_list_ids` → 400; unknown penalty id → 422 and no row created; unknown list id → 404 and no row created; sixth create → 422; update `{penalties: {"<id>": {enabled: false}}}` removes only that one and sets `needs_refresh`; update by a lapsed owner (cancel `regular_user`'s memberships; the token's scopes then drop at the authenticator, so expect the authenticator's 403) and by the service account with a hand-made `books:rankings:write` token (expect 403 `membership_required` from the policy); read-only token on create → 403 `insufficient_scope`.
- [ ] **Step 2: Run** — fail. **Step 3: Implement** controller, concern, resource, routes, config.
- [ ] **Step 4: Write the five operations' OpenAPI entries** (paths, request/response schemas, `x-mcp` blocks, operationIds from Task 12's Interfaces) in `config/api/v1/openapi.yaml`, so `assert_api_conform` validates against them.
- [ ] **Step 5: Run** the new test file — pass. **Step 6: Commit** `feat(api): members manage their rankings over the API`.

### Task 11: Lists, available lists and refresh over the API

**Files:**
- Modify: the Task 10 controller, or create `web-app/app/controllers/api/v1/books/my/ranking_configuration_lists_controller.rb` (builder's choice; keep `Api::Rankings` shared)
- Modify: `web-app/config/routes.rb`
- Test: `web-app/test/controllers/api/v1/books/my/ranking_configuration_lists_controller_test.rb` (or the Task 10 file)

**Interfaces:**
- Produces routes under `scope "my"`: `post "ranking_configurations/:id/lists"` (add), `delete "ranking_configurations/:id/lists"` (remove; `list_ids` as a JSON array body or comma-separated query, like `book_slugs!`), `get "ranking_configurations/:id/available_lists"` (`q` via `text_param!`, paged), `post "ranking_configurations/:id/refresh"`.
- add → `AddLists`; remove → `RemoveLists`; both 1..`ranking_lists_batch_max` ids, non-active or wrong-kind ids → 404 naming them, response `{data: full resource, meta: {added|removed: n}}`.
- available_lists → active lists of the entry's `list_class` not on the config, `search_text(q)` when given, ordered by name then id, rows = `ListResource` with `weight: nil`, `item_count`, `penalty_tags` (Task 7 helper).
- refresh → in-flight run (`!refresh_claimable?`) → 409 `conflict` **before** counting; then the shared cap via `rate_limit to: RefreshCap::LIMIT, within: RefreshCap::WINDOW, scope: RefreshCap::SCOPE, name: RefreshCap::NAME, by: -> { current_principal.user.id }, with: -> { render_problem(::Api::Problem.new(:rate_limited, detail: "...")) }, store: Rails.application.config.x.rate_limit_store, only: :refresh`, declared after the in-flight filter; then `RequestRefresh`; 202 with the full resource.

- [ ] **Step 1: Failing tests**: add two lists → `meta.added == 2`, `needs_refresh`; remove three in one call → `meta.removed == 3`; 1,001 ids → 400; an inactive list id → 404 naming it; `available_lists` includes an active books list not on the config and excludes one that is; `q` narrows; refresh → 202 and `RequestRefresh` called (Mocha `expects(:call)`); during a run → 409 and `RefreshCap.remaining` unchanged; Review Focus 3: increment the shared key 20 times through the **web** action (or the store directly with `RefreshCap.cache_key`), then API refresh → 429, and the reverse (20 API refreshes → web flash refusal). `freeze_time` around the 20-request loops; clear the rate-limit store in setup.
- [ ] **Step 2: Run** — fail. **Step 3: Implement**, including the four operations' OpenAPI entries (as in Task 10 Step 4). **Step 4: Run** — pass. **Step 5: Commit** `feat(api): rankings lists, available lists and refresh`.

### Task 12: OpenAPI, MCP tools, pins, docs

**Files:**
- Modify: `web-app/config/api/v1/openapi.yaml` (review the nine operations' `x-mcp` text written in Tasks 10–11 against Step 1), the MCP server instructions text (find it with `grep -rn "library tools change" web-app/app web-app/config`)
- Modify pins: `web-app/test/controllers/api/v1/openapi_controller_test.rb` (path lists), `web-app/test/lib/mcp/tool_directory_test.rb` (39 → 48 tools, 38 → 47 non-composite), `web-app/test/lib/mcp/admin_catalog_test.rb` (public 38 → 47; admin 95 unchanged), `web-app/test/controllers/developers_controller_test.rb` (39 → 48)
- Modify docs: `docs/features/public-api.md`, `docs/features/mcp-server.md`, `docs/features/user-ranking-configurations.md`

**Interfaces:**
- operationIds (tool names are their snake_case): `listMyRankingConfigurations`, `getMyRankingConfiguration`, `createMyRankingConfiguration`, `updateMyRankingConfiguration`, `deleteMyRankingConfiguration` (`destructive: true`), `addMyRankingConfigurationLists`, `removeMyRankingConfigurationLists` (`destructive: true`), `listMyRankingConfigurationAvailableLists`, `refreshMyRankingConfiguration`. `security` per Task 10/11 scopes. `x-domain: books`.

- [ ] **Step 1:** Check the nine operations as a set. Their `x-mcp` descriptions must carry, in the agent's terms: make all changes first and recalculate once (a run takes a few minutes and costs one of 20 a day; `refreshes_remaining` on get says what is left; create's first run is free); after create or refresh, poll `get_my_ranking_configuration` until `refresh_status` is `idle` or `failed` before reading results through the `list_ranking_configuration_*` tools with the same id; `settings`/`penalties` are changes on top of the starting point; to leave out a kind of list, find its penalty in `list_penalties`, page `list_lists` (each row has `penalty_tags`) and pass the matching ids as `exclude_list_ids`; `available_lists` finds lists not on the official ranking (year lists and others); delete and remove-lists: confirm with the user first. Add one line to the server instructions: rankings tools change the member's own rankings; confirm before deleting a ranking or removing lists.
- [ ] **Step 2:** Run `bin/rails test test/integration/api/v1/ test/lib/mcp/ test/controllers/api/ test/controllers/developers_controller_test.rb` — fix contract coverage (every new operation exercised) and bump the pins.
- [ ] **Step 3:** Docs: `public-api.md` (new scope, operations, penalty ids/tags, what ranking ids are addressable), `mcp-server.md` (tools, re-approval note), feature doc (API section).
- [ ] **Step 4:** Full `bin/rails test`, `bundle exec standardrb`, `CI=1 bin/rails zeitwerk:check`; `yarn test:e2e --project=books-member -g "developers|ranking"` (the /developers page lists tools).
- [ ] **Step 5: Commit** `feat(mcp): rankings tools; docs`.
- [ ] **Step 6: Acceptance (manual, on dev):** connect Claude Code to `https://dev-new.thegreatestbooks.org/api/mcp` as the E2E member, approve `books:rankings:write`, and say: "Build me a ranking called 'Only critics' that only includes lists that are critic based, not user based." Pass = a ranking exists without the "Voters: not critics, authors, or experts" lists, `RefreshCap.remaining` for that user is still 20, and the agent reports top books from it. Record the outcome in the PR description; if the agent needs more than ~12 tool calls, note which ones, as input to the list-filtering spec.
