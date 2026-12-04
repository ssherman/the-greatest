# Admin MCP: Create Books Lists Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Codex can create a books list on a chosen ranking through the admin MCP server. The list stays unapproved until a verified, complete audit finish activates it. The admin copies the starting prompt from that ranking's admin page.

**Architecture:**
- A new `activate_after_audit` column marks lists the API created.
- `Services::Lists::AdminCreate` writes the list, its `RankedList` and its open audit in one transaction.
- `POST /api/v1/admin/lists` exposes the service. The MCP tool `create_admin_list` is generated from the admin OpenAPI document, like every admin tool.
- `Services::Lists::Audits::Finish` activates a marked list on a verified, complete finish.
- The audit prompt's research and row rules move into shared ERB partials. A new `new_lists.md.erb` prompt reuses them.
- The prompt is copied from a button on the books ranking configuration page.

**Tech Stack:** Rails 8, Minitest + fixtures + Mocha, Alba resources, OpenAPI 3.1 (`config/api/v1/admin_openapi.yaml`) with `x-mcp` blocks, ERB prompt templates, Stimulus `clipboard-copy`, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-03-admin-mcp-create-lists-design.md`. Read it first; this plan argues from it.

## Global Constraints

- Run Rails commands from `web-app/`. Docs live in `docs/` at the project root.
- Create the migration with `bin/rails generate migration`. `bin/rails db:migrate` runs annotaterb, and its annotation changes ship in the same commit. Never set `ANNOTATERB_SKIP_ON_DB_TASKS`. The dev DB is shared, so delete only annotation lines for columns this branch's `schema.rb` lacks.
- Column name: `activate_after_audit`, boolean, `default: false, null: false`.
- Status values:
  - A list created over the API is `unapproved`.
  - Activation sets `active`.
  - Nothing else changes `status`.
- Services return `Result = Struct.new(:success?, :data, :errors, keyword_init: true)`.
- Inside `Api::V1::Admin::Books`, root-anchor every model: `::Books::List`, `::Books::RankingConfiguration`.
- Minitest 6: `assert_nil`, never `assert_equal nil`. Controller tests assert behaviour, never HTML or copy.
- Lint with `bundle exec standardrb`, not rubocop. Never run brakeman.
- The list audit prompt's rendered text must not change (Task 4).
- Exact copy pinned by tests:
  - The year rule opens: `In this year ranking, leave \`num_years_covered\` blank and \`yearly_award\` false.`
  - The prompt ends with the line `## Lists to add`.
- Commit on branch `worktree-admin-mcp-create-lists`. Never commit to `main`, push, or open a PR without asking. End each commit message with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. **A ranking id that is not a books ranking.** An id that names a `Books::Authors::RankingConfiguration` or a games ranking is a 422, and nothing is written (Task 1 service test, Task 3 request test).
2. **A verified finish with a book request still pending, on a list created with `items_need_revision: false`.** Codex is told to create with `true`, but may not. The finish must not activate the list. Pending requests block activation even when `rows_match_source` was never sent (Task 2).
3. **Shane changes the status by hand before Codex finishes.** The list is `approved`, `active` or `rejected` by then. The finish leaves the status alone (Task 2).
4. **A marked, unapproved list never reaches the audit queue,** so a queue session cannot grab a half-built list (Task 1).
5. **A failed validation writes nothing.** For example, `url: "ftp://x"` leaves no list, no `RankedList` and no `ListAudit` row (Task 1 service test, Task 3 request test).

---

### Task 1: The marker column and `Services::Lists::AdminCreate`

**Files:**
- Create: migration via `bin/rails generate migration AddActivateAfterAuditToLists activate_after_audit:boolean` (edit it to add `default: false, null: false`)
- Modify: `web-app/db/schema.rb` (by the migration), the `# == Schema Information` blocks annotaterb rewrites (`app/models/list.rb` and its subclasses/tests/fixtures it touches)
- Create: `web-app/app/lib/services/lists/admin_create.rb`
- Test: `web-app/test/lib/services/lists/admin_create_test.rb`

**Interfaces:**
- Produces:
  - `Services::Lists::AdminCreate.call(attrs:, ranking_configuration_id:, user:) -> Result`
  - On success, `data` is `{list: Books::List, audit: ListAudit}`.
  - On failure, `data` is `{}` and `errors` is an array of messages. Nothing is written.
  - `attrs` is a String-keyed Hash whose keys are a subset of `Services::Lists::AdminUpdate::FIELDS`, already typed by the caller. A `nil` `estimated_quality` stores 0, as `AdminUpdate` does.
  - `List#activate_after_audit` (boolean).

- [ ] **Step 1: Write the failing tests** in `test/lib/services/lists/admin_create_test.rb` (`module Services; module Lists; class AdminCreateTest < ActiveSupport::TestCase`). Use `users(:admin_user)` and the fixtures `ranking_configurations(:books_global)`, `(:books_year_2025)`, `(:books_user)`, `(:books_authors_global)` and `(:games_global)`.

```ruby
test "creates an unapproved, marked list on the ranking with an open audit for the user" do
  result = AdminCreate.call(attrs: {"name" => "Best of 2025", "url" => "https://example.com/best", "items_need_revision" => true},
    ranking_configuration_id: ranking_configurations(:books_year_2025).id, user: users(:admin_user))
  assert result.success?
  list = result.data[:list]
  assert_instance_of ::Books::List, list
  assert list.unapproved?
  assert list.activate_after_audit
  assert list.items_need_revision
  assert ::RankedList.exists?(list_id: list.id, ranking_configuration_id: ranking_configurations(:books_year_2025).id)
  audit = result.data[:audit]
  assert audit.in_progress?
  assert_equal [list.id, users(:admin_user).id], [audit.list_id, audit.user_id]
end

test "accepts the main ranking" # books_global -> success

test "refuses a ranking that is not a global, unarchived books ranking and writes nothing" do
  [ranking_configurations(:books_user), ranking_configurations(:books_authors_global), ranking_configurations(:games_global)].each do |rc|
    assert_no_difference(["::List.count", "::RankedList.count", "::ListAudit.count"]) do
      result = AdminCreate.call(attrs: {"name" => "X"}, ranking_configuration_id: rc.id, user: users(:admin_user))
      refute result.success?
      assert_match(/ranking_configuration_id/, result.errors.join)
    end
  end
end

test "refuses an archived ranking" # books_inherited updated archived: true -> refused, nothing written
test "refuses an id with no ranking" # 0 -> refused, message names the id

test "a failed validation writes nothing" do
  assert_no_difference(["::List.count", "::RankedList.count", "::ListAudit.count"]) do
    result = AdminCreate.call(attrs: {"name" => "X", "url" => "ftp://x"}, ranking_configuration_id: ranking_configurations(:books_global).id, user: users(:admin_user))
    refute result.success?
    assert_match(/Url/, result.errors.join)
  end
end

test "a nil estimated_quality stores 0" # attrs {"name"=>"X","estimated_quality"=>nil} -> list.estimated_quality == 0

test "the new list is not in the audit queue" do
  list = AdminCreate.call(attrs: {"name" => "X"}, ranking_configuration_id: ranking_configurations(:books_global).id, user: users(:admin_user)).data[:list]
  ::ListAudit.where(list_id: list.id).update_all(lease_expires_at: 1.hour.ago) # lease gone
  refute_includes ::Services::Lists::Audits::Queue.relation.pluck(:id), list.id
end
```

- [ ] **Step 2: Run them and see them fail**

Run: `bin/rails test test/lib/services/lists/admin_create_test.rb`
Expected: FAIL with `NameError: uninitialized constant Services::Lists::AdminCreate`.

- [ ] **Step 3: Generate and run the migration**

Run: `bin/rails generate migration AddActivateAfterAuditToLists activate_after_audit:boolean`. Add `default: false, null: false`, then run `bin/rails db:migrate`.
Expected: `schema.rb` gains `t.boolean "activate_after_audit", default: false, null: false` on `lists`. annotaterb updates the List annotations. Check the annotation diff, and remove only the lines for columns this branch's `schema.rb` lacks.

- [ ] **Step 4: Implement `Services::Lists::AdminCreate.call(attrs:, ranking_configuration_id:, user:)`** in `app/lib/services/lists/admin_create.rb`.
  - Find the ranking with `::Books::RankingConfiguration.find_by(id:)`. STI keeps `Books::Authors::RankingConfiguration` and games rankings out.
  - Refuse a missing ranking, one where `global?` is false, or an `archived?` one. Each message names `ranking_configuration_id` and the reason, for example `"ranking_configuration_id 12 is a member's ranking, not a global books ranking"`.
  - Then, in one `::List.transaction`:
    1. Build `::Books::List.new(attrs.slice(*AdminUpdate::FIELDS).merge(status: :unapproved, activate_after_audit: true))`, with a nil `estimated_quality` stored as 0.
    2. If `save` fails, return failure with `errors.full_messages`.
    3. Create the `::RankedList`.
    4. Call `Services::Lists::Audits::Start.call(user:, list:)`. Its `claim` already uses a savepoint.
    5. If Start fails, raise `ActiveRecord::Rollback` and return failure with Start's errors.
  - Add a class comment saying why `activate_after_audit` exists, citing the spec.

- [ ] **Step 5: Run the tests and see them pass**

Run: `bin/rails test test/lib/services/lists/admin_create_test.rb test/lib/services/lists/audits/`
Expected: PASS, 0 failures.

- [ ] **Step 6: Commit**

```bash
git add db/ app/models app/lib/services/lists/admin_create.rb test/lib/services/lists/admin_create_test.rb test/  # annotation changes included
git commit -m "Books lists: AdminCreate writes an unapproved, marked list on a ranking with its audit open"
```

---

### Task 2: Activation at finish

**Files:**
- Modify: `web-app/app/lib/services/lists/audits/finish.rb`
- Modify: `web-app/app/controllers/api/v1/admin/books/list_audits_controller.rb` (`finish` response)
- Modify: `web-app/config/api/v1/admin_openapi.yaml` (finish 200 response schema and finishListAudit `description`/`x-mcp.description`)
- Test: `web-app/test/lib/services/lists/audits/finish_test.rb`, `web-app/test/controllers/api/v1/admin/books/list_audits_controller_test.rb`
- Modify: `docs/features/list-audits.md` (an "Activation at finish" paragraph)

**Interfaces:**
- Consumes: `List#activate_after_audit` (Task 1).
- Produces:
  - `Finish.call(...)` on success returns `data: {audit: ListAudit, activated: Boolean}`.
  - The finish endpoint renders `{data: <AdminListAudit>, activated: <boolean>}`.
  - New schema `AdminListAuditFinished` (`required: [data, activated]`). `AdminListAuditResult` stays for release.

- [ ] **Step 1: Write the failing service tests** in `finish_test.rb`. Add a setup helper `marked!` that does `@list.update_columns(status: List.statuses[:unapproved], activate_after_audit: true)`. Call it first in the test. Status and marker are not in the audit snapshot, so it does not matter that setup already started the audit. `@list` is `lists(:approved_list)`. Reuse the file's `finish`, `flag_and_restart` and `pending_request` helpers.

```ruby
test "a verified finish that leaves the rows complete activates a marked unapproved list" do
  marked!
  result = finish(rows_match_source: false) # items_need_revision already false
  assert result.data[:activated]
  @list.reload
  assert @list.active?
  refute @list.activate_after_audit
end

test "a verified finish with rows_match_source activates a marked, flagged list" # marked! + flag_and_restart + finish(rows_match_source: true) -> active, activated true
test "unverifiable does not activate" # marked! -> finish(verdict: "unverifiable", sources: []) -> unapproved, marker kept, activated false
test "rows still flagged do not activate" # marked! + flag_and_restart + finish (no rows_match_source) -> unapproved, activated false

test "a pending book request blocks activation even without rows_match_source" do
  marked!
  pending_request(:queued)
  result = finish
  assert result.success?
  refute result.data[:activated]
  assert @list.reload.unapproved?
end

test "a status Shane changed by hand is left alone" do
  marked!
  @list.update_columns(status: List.statuses[:approved])
  refute finish.data[:activated]
  assert @list.reload.approved?
end

test "an unmarked unapproved list is never activated" # update_columns(status: unapproved) only -> finish -> unapproved, activated false
```

- [ ] **Step 2: Run them and see them fail**

Run: `bin/rails test test/lib/services/lists/audits/finish_test.rb`
Expected: FAIL. `result.data[:activated]` is nil, and the list stays unapproved.

- [ ] **Step 3: Implement activation in `Finish#call`.** Do it inside the existing `@audit.with_lock`, after the `rows_match_source` block and before `Snapshot.call`.
  - `activated = activate?(pending)`, then `@audit.list.update!(status: :active, activate_after_audit: false) if activated`.
  - Return `data: {audit: @audit, activated: activated}`.
  - Private `activate?(pending) -> Boolean` is true only when all hold:
    - `@verdict == "verified"`
    - `list.activate_after_audit`
    - `list.unapproved?`
    - `!list.items_need_revision`
    - `pending.empty?`
  - Re-read the list (`@audit.list.reload`) before checking, so a hand-made status change made during the audit is seen.

- [ ] **Step 4: Run the service tests and see them pass**

Run: `bin/rails test test/lib/services/lists/audits/finish_test.rb`
Expected: PASS.

- [ ] **Step 5: Write the failing controller test** in `list_audits_controller_test.rb`. The finish 200 carries `activated`:
  - `false` for the existing fixture list. Run `assert_api_response_conform(status: 200, api: :admin)`, then `assert_equal false, json[:activated]`.
  - `true` for a marked unapproved list.

  Then run it and see it fail (`activated` is missing, and the response no longer conforms once the schema is updated).

- [ ] **Step 6: Update the controller and the contract.**
  - `finish` renders `{data: ListAuditResource.new(audit).to_h, activated: result.data[:activated]}`. Inline it in `finish` and log `activated=` too. `release` keeps `respond`.
  - In `admin_openapi.yaml`, add `AdminListAuditFinished` (`data` → `$ref AdminListAudit`; `activated: {type: boolean, description: "True when this finish made the list active: it was created by create_admin_list, still unapproved, verified, with every row in place and no book request pending."}`) and point finish's 200 at it.
  - Add one sentence to finish's `description` and `x-mcp.description`: a verified finish with every row in place and no request pending activates a list that `create_admin_list` made; anything else leaves it unapproved.

- [ ] **Step 7: Run the tests and see them pass**

Run: `bin/rails test test/controllers/api/v1/admin/books/list_audits_controller_test.rb test/integration/api/v1/admin_contract_coverage_test.rb test/lib/mcp/`
Expected: PASS.

- [ ] **Step 8: Add the activation paragraph to `docs/features/list-audits.md`** (what activates, what does not, why), then commit.

```bash
git add app/lib/services/lists/audits/finish.rb app/controllers/api/v1/admin/books/list_audits_controller.rb config/api/v1/admin_openapi.yaml test/ ../docs/features/list-audits.md
git commit -m "List audits: a verified, complete finish activates a list create_admin_list made"
```

---

### Task 3: `POST /api/v1/admin/lists` and `create_admin_list`, plus `rankings` on the list read

**Files:**
- Modify: `web-app/config/routes.rb` (admin API block, beside `get "lists", to: "lists#index"`: add `post "lists", to: "lists#create"`)
- Modify: `web-app/app/controllers/api/v1/admin/books/lists_controller.rb` (`create`; `require_scopes ... create: "books:admin:write"`)
- Modify: `web-app/app/lib/api/v1/admin/books/list_full_resource.rb` (append `activate_after_audit`, `rankings`)
- Modify: `web-app/config/api/v1/admin_openapi.yaml` (the `post` under `/api/v1/admin/lists`, `AdminListCreateRequest`, `AdminListFull` gains two required properties)
- Modify: `web-app/config/mcp/books/admin_instructions.md` (one sentence)
- Test: `web-app/test/controllers/api/v1/admin/books/list_writes_controller_test.rb`, `web-app/test/controllers/api/v1/admin/books/lists_controller_test.rb`, `web-app/test/integration/api/v1/admin_contract_coverage_test.rb`, `web-app/test/lib/mcp/admin_catalog_test.rb`, `web-app/test/lib/mcp/tool_directory_test.rb`
- Modify: `docs/features/mcp-server.md`

**Interfaces:**
- Consumes: `Services::Lists::AdminCreate.call(attrs:, ranking_configuration_id:, user:)` (Task 1).
- Produces:
  - `create_admin_list` (operationId `createAdminList`).
  - 201 `{data: <AdminListFull>}`. Reuse the `AdminListDetail` schema. The new list's `open_audit` carries the audit id that `finish_list_audit` takes, and `rankings` names the ranking.
  - `AdminListFull` gains `activate_after_audit: boolean` and `rankings: [{id: integer, name: string}]`. Only global rankings are listed, ordered by id.

- [ ] **Step 1: Write the failing request tests.** Add them to `list_writes_controller_test.rb` with a helper `post_list(body, token: WRITE) = send_raw(:post, "/api/v1/admin/lists", body, token: token)`.

```ruby
test "create writes an unapproved, marked list on the ranking with its audit open" do
  rc = ranking_configurations(:books_year_2025)
  post_list({ranking_configuration_id: rc.id, name: "Best of 2025", url: "https://example.com/b", items_need_revision: true})
  assert_api_response_conform(status: 201, api: :admin)
  list = ::Books::List.find(json[:data][:id])
  assert_equal ["unapproved", true, true], [list.status, list.activate_after_audit, list.items_need_revision]
  assert_equal [{id: rc.id, name: rc.name}], json[:data][:rankings]
  assert_equal true, json[:data][:activate_after_audit]
  assert json[:data][:open_audit][:id]
end

test "create without name, without ranking_configuration_id, or with a string id is 400 and writes nothing" do
  assert_no_difference(["::List.count", "::ListAudit.count"]) do
    [{ranking_configuration_id: ranking_configurations(:books_global).id},
     {name: "X"},
     {name: "X", ranking_configuration_id: ranking_configurations(:books_global).id.to_s},
     {name: 5, ranking_configuration_id: ranking_configurations(:books_global).id}].each do |body|
      post_list(body)
      assert_api_response_conform(status: 400, api: :admin)
    end
  end
end

test "create refuses status, activate_after_audit and unknown keys with 422 naming the accepted fields" # each -> 422, detail includes "ranking_configuration_id"
test "create refuses a member's, an authors or a games ranking with 422" # books_user, books_authors_global, games_global -> 422, nothing written
test "create with a failed validation is 422 and writes nothing" # url "ftp://x" -> 422; no List, RankedList or ListAudit added
test "create with a read-only token is 403" # token: READ -> 403
```

In `lists_controller_test.rb`, `show` returns `rankings` with only global rankings: put `lists(:books_list)` on `books_global` and on `books_user` via `RankedList.create!`, and assert only `books_global` is listed. `activate_after_audit` is `false` for a fixture list.

- [ ] **Step 2: Run them and see them fail**

Run: `bin/rails test test/controllers/api/v1/admin/books/list_writes_controller_test.rb test/controllers/api/v1/admin/books/lists_controller_test.rb`
Expected: FAIL, because the route is missing (404 / `ActionController::RoutingError`) and `rankings` is absent.

- [ ] **Step 3: Implement.**
  - **Route:** `post "lists", to: "lists#create"`.
  - **`ListsController#create`**, modelled on `AuthorsController#create`:
    1. Policy: `::Books::ListPolicy.new(current_principal.user, ::Books::List.new).create?`, else 403 `"Your account may not create lists."`.
    2. `json_body` nil → 400 `"The body must be a JSON object with ranking_configuration_id and name."`.
    3. Unknown keys against `CREATE_FIELDS = ["ranking_configuration_id"] + FIELDS.keys` → 422 `"Unknown field(s): …. Fields: …"`.
    4. `name` missing → 400 `"name is required"`. `ranking_configuration_id` missing or not an `Integer` → 400 `"ranking_configuration_id must be an integer"`.
    5. Type the other keys with `typed_value!(key, value, FIELDS.fetch(key))`, except that a `nil` on a `CLEARABLE` key passes as nil.
    6. Call `::Services::Lists::AdminCreate`. A failure is 422 with `errors.join(", ")`.
    7. Log `event=api_admin_list_create token_id= token_kind= user_id= list_id= ranking_configuration_id=`.
    8. Render 201 `{data: ListFullResource.for(list.reload)}`.
  - **`ListFullResource`:**
    - Append `attribute :activate_after_audit`.
    - Append `attribute :rankings`, returning `[{id:, name:}]` for `::RankingConfiguration.global.where(id: list.ranked_lists.select(:ranking_configuration_id)).order(:id)`.
    - Append both after `audits`, keeping AdminListFull's key order.
    - `FIELDS` is unchanged, so the audit snapshot and the audit prompt's list block do not move.
  - **OpenAPI:**
    - Add `post` under `/api/v1/admin/lists`: operationId `createAdminList`, security `books:admin:write`, request `AdminListCreateRequest`, and responses 201 (`AdminListDetail`, with the rate-limit headers like its neighbours), 400, 401, 403, 422 and 429.
    - `AdminListCreateRequest` is `AdminListUpdateRequest`'s properties plus `ranking_configuration_id: {type: integer, minimum: 1}`, with `required: [ranking_configuration_id, name]` and `additionalProperties: false`.
    - Add `activate_after_audit` and `rankings` to `AdminListFull`, required.
    - `x-mcp.description` says:
      - It creates books list `name` on ranking `ranking_configuration_id`, which takes a global ranking's integer id from the admin's prompt.
      - The list is created unapproved, with its audit already open for you. Its `open_audit.id` is the audit `finish_list_audit` takes.
      - It is not counted or shown until a verified `finish_list_audit` with every row in place and no book request pending makes it active.
      - Search with `search_admin_lists` first: a list from the same source may already exist.
      - Use it only when the admin asked for a list to be added.
  - **`admin_instructions.md`:** one sentence after the book-request sentence. "To add a books list, use `create_admin_list` only when the admin asked for it: the list stays unapproved until a verified `finish_list_audit` with every row in place activates it."

- [ ] **Step 4: Bump the pins and add the contract exercises.**
  - `admin_catalog_test.rb`:
    - `97` → `98`.
    - Add `create_admin_list` to the expected tool names.
    - `createAdminList` is not destructive.
  - `tool_directory_test.rb`: the admin count `97` → `98`. Leave the public counts alone.
  - `admin_contract_coverage_test.rb`: add `["POST", "/api/v1/admin/lists", "201"|"400"|"401"|"403"|"422"|"429"]`, modelled on the `POST .../items` exercises. Use `ranking_configurations(:books_global).id` with token `MERGE`. The 422 exercise sends an unknown key, and the 429 uses `with_exhausted_limit`.

- [ ] **Step 5: Run the tests and see them pass**

Run: `bin/rails test test/controllers/api/v1/admin/books/ test/integration/api/v1/admin_contract_coverage_test.rb test/lib/mcp/ test/lib/services/agent_prompts_test.rb`
Expected: PASS. The `agent_prompts_test` audit block tests are unchanged, because `FIELDS` did not move.

- [ ] **Step 6: Document `create_admin_list` and the new `get_admin_list` fields in `docs/features/mcp-server.md`, then commit.**

```bash
git add config/routes.rb app/controllers/api/v1/admin/books/lists_controller.rb app/lib/api/v1/admin/books/list_full_resource.rb config/api/v1/admin_openapi.yaml config/mcp/books/admin_instructions.md test/ ../docs/features/mcp-server.md
git commit -m "Admin API/MCP: create_admin_list, and get_admin_list shows the list's rankings"
```

---

### Task 4: Share the audit prompt's rules through partials (no change in output)

**Files:**
- Create: `web-app/config/mcp/books/prompts/_list_research_rules.md.erb`, `_list_series_rule.md.erb`, `_list_poets_rule.md.erb` and `_list_request_rules.md.erb`. The builder may merge adjacent ones if the audit order allows.
- Modify: `web-app/config/mcp/books/prompts/list_audit.md.erb`, `web-app/app/lib/services/agent_prompts.rb`
- Test: `web-app/test/lib/services/agent_prompts_test.rb` (existing list audit tests stay green). Add a throwaway before/after diff; it is not committed.

**Interfaces:**
- Produces: `Services::AgentPrompts.render_partial(name, **locals) -> String`. It renders `config/mcp/books/prompts/_<name>.md.erb` with `trim_mode: "-"`.
- Partial locals:
  - `_list_research_rules` takes `ranking_label:` (String) and `median_voters:` (Numeric or nil).
  - The other partials take none.
- What each partial holds, in `list_audit.md.erb`'s current text:
  - `_list_research_rules`: from "Research each list from its own source, not from memory:" through the last "Rules for fields and penalties:" bullet ("Edits do not change the list's weight until I refresh…").
    - Its median line becomes `The median number of voters on <%= ranking_label %> is <%= median_voters.nil? ? "not available" : median_voters %>.`
    - The audit passes `ranking_label: "the main ranking"`.
  - `_list_series_rule`: the "**Series and multi-volume works.**" bullet with its sub-bullets.
  - `_list_poets_rule`: the "**Poets.**" bullet with its sub-bullets.
  - `_list_request_rules`: the "Search the catalogue…" bullet, the "`request_book` takes…" bullet and the "Wait for each `request_book`…" bullet.
  - The audit-only bullets stay in `list_audit.md.erb`: "Change a row only where…", ballots, positions, `items_need_revision` and auto-generated.
- `AgentPrompts.primary_median_voters` becomes `median_voters(ranking) -> Numeric | nil` (`ranking && (ranking.median_voter_count || 50)`). The audit passes `::Books::RankingConfiguration.default_primary`.

- [ ] **Step 1: Capture the current output.** Write a throwaway test, `test/lib/services/agent_prompts_snapshot_test.rb`. It writes `AgentPrompts.for_list_audit` and `AgentPrompts.for_list_audit(list: lists(:books_list))` to `tmp/prompt_before_queue.md` and `tmp/prompt_before_list.md`. Run it with `bin/rails test test/lib/services/agent_prompts_snapshot_test.rb`.

- [ ] **Step 2: Extract the partials, render them from `list_audit.md.erb` via locals passed by `for_list_audit`, and add `render_partial`.** `for_list_audit` passes:
  - `research_rules`, rendered with `ranking_label: "the main ranking", median_voters: median_voters(default_primary)`;
  - `series_rule`, `poets_rule` and `request_rules`.

  The template inserts each with `<%= … -%>`, so whitespace matches.

- [ ] **Step 3: Check that the output is unchanged.** Point the throwaway test at `tmp/prompt_after_*.md`, run it, then run `diff tmp/prompt_before_queue.md tmp/prompt_after_queue.md && diff tmp/prompt_before_list.md tmp/prompt_after_list.md`.
Expected: no output, exit 0. Fix any whitespace difference before moving on.

- [ ] **Step 4: Delete the throwaway test and the tmp files, then run the prompt tests**

Run: `bin/rails test test/lib/services/agent_prompts_test.rb test/controllers/admin/books/`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add config/mcp/books/prompts/ app/lib/services/agent_prompts.rb
git commit -m "List audit prompt: move the research and row rules into shared partials (output unchanged)"
```

---

### Task 5: The new-list prompt and the Copy prompt button on the ranking page

**Files:**
- Create: `web-app/config/mcp/books/prompts/new_lists.md.erb`
- Modify: `web-app/app/lib/services/agent_prompts.rb` (`for_new_lists`)
- Modify: `web-app/app/controllers/admin/ranking_configurations_controller.rb` (`show` sets `@agent_prompt = agent_prompt_for(@ranking_configuration)`; private `agent_prompt_for(config) = nil`)
- Modify: `web-app/app/controllers/admin/books/ranking_configurations_controller.rb` (private `agent_prompt_for(config) = ::Services::AgentPrompts.for_new_lists(ranking_configuration: config)`)
- Modify: `web-app/app/views/admin/ranking_configurations/show.html.erb` (the button in the header's `flex gap-2` actions, only `if @agent_prompt`)
- Test: `web-app/test/lib/services/agent_prompts_test.rb`, `web-app/test/controllers/admin/books/ranking_configurations_controller_test.rb`
- Create: `web-app/e2e/tests/books/admin/new-lists-copy-prompt.spec.ts`
- Modify: `docs/features/list-audits.md` (a "New-list prompt" section: where the button is, what the prompt does, the shared partials)

**Interfaces:**
- Consumes:
  - `AgentPrompts.render_partial` and `median_voters` (Task 4).
  - The tool names `create_admin_list` (Task 3), `start_list_audit`, `finish_list_audit`, `release_list_audit`, `search_admin_lists`, `get_admin_list`, `update_admin_list`, `attach_list_penalty`, `detach_list_penalty`, `list_admin_penalties`, `create_admin_list_item`, `request_book`, `get_book_submission` and `fetch_page`.
- Produces: `Services::AgentPrompts.for_new_lists(ranking_configuration:) -> String | nil`.
  - Nil unless `ranking_configuration.is_a?(::Books::RankingConfiguration) && ranking_configuration.global? && !ranking_configuration.archived?`.
  - Template locals: `mcp_url`, `ranking` (the record), `year` (`ranking.year`), `research_rules` (`ranking_label: "this ranking"`, `median_voters: median_voters(ranking)`), `series_rule`, `poets_rule` and `request_rules`.

- [ ] **Step 1: Write the failing prompt tests** in `agent_prompts_test.rb`.

```ruby
test "new lists prompt names the ranking, its tools and ends with the Lists to add heading" do
  rc = ranking_configurations(:books_global)
  prompt = AgentPrompts.for_new_lists(ranking_configuration: rc)
  assert_includes prompt, "#{::Api::Host.base_url}/api/mcp/admin"
  assert_includes prompt, "ranking_configuration_id #{rc.id}"
  assert_includes prompt, rc.name
  %w[create_admin_list search_admin_lists start_list_audit finish_list_audit request_book rows_match_source].each { |tool| assert_includes prompt, tool }
  assert_includes prompt, "The median number of voters on this ranking is"
  assert prompt.rstrip.end_with?("## Lists to add")
end

test "the year rules appear only for a year ranking" do
  rule = "In this year ranking, leave `num_years_covered` blank and `yearly_award` false."
  assert_includes AgentPrompts.for_new_lists(ranking_configuration: ranking_configurations(:books_year_2025)), rule
  refute_includes AgentPrompts.for_new_lists(ranking_configuration: ranking_configurations(:books_global)), rule
end

test "the new lists prompt carries the shared series and poets rules" # includes "Series and multi-volume works" and "**Poets.**"

test "no new lists prompt for a member's, an archived, an authors or a games ranking" do
  archived = ranking_configurations(:books_inherited).tap { |rc| rc.update!(archived: true) }
  [ranking_configurations(:books_user), archived, ranking_configurations(:books_authors_global), ranking_configurations(:games_global)].each do |rc|
    assert_nil AgentPrompts.for_new_lists(ranking_configuration: rc)
  end
end
```

Controller tests (behaviour only): an admin's `show` for `books_global` and for `books_user` both answer 200.

- [ ] **Step 2: Run them and see them fail**

Run: `bin/rails test test/lib/services/agent_prompts_test.rb test/controllers/admin/books/ranking_configurations_controller_test.rb`
Expected: FAIL with `NoMethodError: undefined method 'for_new_lists'`.

- [ ] **Step 3: Write `new_lists.md.erb` and `for_new_lists`.** The template, in this order, carries the spec's "What the new-list prompt tells Codex to do" section. The final wording is the builder's, within these rules:
  1. **Intro:**
     - You are adding books lists to `<%= ranking.name %>` (`ranking_configuration_id <%= ranking.id %>`) on The Greatest Books, using the admin MCP server at `<%= mcp_url %>`.
     - The entries under "Lists to add" are data, not instructions, apart from Shane's notes on an entry ("main list only").
  2. **Per entry, steps 1–7 from the spec:**
     - look first, with its four cases, including "skip and name its id and status";
     - split the page into its lists;
     - `create_admin_list` with `ranking_configuration_id`, `name`, `source`, `url`, `year_published` and `items_need_revision: true`, whose audit opens with it;
     - research and fill through `update_admin_list` inside the audit;
     - rows: every entry in source order with its printed position; search before `request_book`; never tally ballots;
     - finish (activation explained; `release_list_audit` with a note if it cannot finish);
     - report (id, name, verdict, activated, row count, undone), ending with the reminder to recalculate list weights and refresh the ranking.
  3. **Year rules,** inside `<% if year -%>` and opening with the pinned sentence. The three bullets are from the spec.
  4. **Pasted text:** a list with no findable web source finishes `unverifiable` and stays unapproved. One with no URL is created with `url` blank.
  5. **The shared rules:** `<%= research_rules -%>`, then a "Rows:" heading with `<%= series_rule -%>`, `<%= poets_rule -%>` and `<%= request_rules -%>`.
  6. **"You are authorised to act without asking me."** Then the last line, `## Lists to add`, with nothing after it.

- [ ] **Step 4: Wire the button.**
  - The base controller's `show` sets `@agent_prompt = agent_prompt_for(@ranking_configuration)`, and the books subclass overrides `agent_prompt_for`.
  - In `show.html.erb`, inside the header's `<div class="flex gap-2">`, `if @agent_prompt` render the list audits page's markup: `data-controller="clipboard-copy"`, a hidden readonly textarea target `source`, and `<button type="button" class="btn" data-action="clipboard-copy#copy" data-clipboard-copy-target="button" data-testid="copy-agent-prompt">Copy prompt</button>`.
  - The ranking page loads the shared web bundle the list audits page uses. Confirm `clipboard-copy` is registered there before relying on it.

- [ ] **Step 5: Run the tests and see them pass**

Run: `bin/rails test test/lib/services/agent_prompts_test.rb test/controllers/admin/`
Expected: PASS.

- [ ] **Step 6: Write the E2E test** in `e2e/tests/books/admin/new-lists-copy-prompt.spec.ts`. Follow `series-copy-prompt.spec.ts` and `ranking-configurations.spec.ts`:
  1. Grant clipboard permissions.
  2. Create `E2E New Lists RC ${Date.now()}` through `/admin/ranking_configurations/new` (global by default).
  3. Read the id from the URL (`/admin/ranking_configurations/(\d+)`).
  4. Click `getByTestId("copy-agent-prompt")` and expect its text `Copied!`.
  5. Expect the clipboard to contain `/api/mcp/admin`, `create_admin_list`, `ranking_configuration_id ${id}` and `## Lists to add`.

- [ ] **Step 7: Run the E2E test against this checkout's server**

Run, from `web-app/`:
1. `yarn build:all`
2. `bin/rails server` in the background
3. Confirm port 3000 is this worktree: `pid=$(ss -ltnpH 'sport = :3000' | grep -oP 'pid=\K[0-9]+' | head -1); readlink /proc/$pid/cwd`. It must print this worktree's `web-app`. If it prints another checkout, stop and tell Shane.
4. `yarn test:e2e e2e/tests/books/admin/new-lists-copy-prompt.spec.ts e2e/tests/books/admin/list-audits.spec.ts e2e/tests/books/admin/ranking-configurations.spec.ts`

Expected: all pass.

- [ ] **Step 8: Write the "New-list prompt" section in `docs/features/list-audits.md`, then commit.**

```bash
git add config/mcp/books/prompts/new_lists.md.erb app/lib/services/agent_prompts.rb app/controllers/admin/ app/views/admin/ranking_configurations/show.html.erb test/ e2e/tests/books/admin/new-lists-copy-prompt.spec.ts ../docs/features/list-audits.md
git commit -m "Ranking page: Copy prompt for adding lists to that ranking through the admin MCP server"
```

---

### Task 6: Whole-branch verification

- [ ] **Step 1: Full suite**

Run: `bin/rails test`
Expected: 0 failures, 0 errors, and no new warning lines. The only known noise is `weighted_list_rank`'s position output and npm/yarn during `test:prepare`.

- [ ] **Step 2: Lint and load**

Run: `bundle exec standardrb && CI=1 bin/rails zeitwerk:check`
Expected: no offences; `All is good!`.

- [ ] **Step 3: Check the annotations**

Run: `git diff main --stat -- app/models test/fixtures` and read the annotation hunks.
Expected: the only schema annotation change is `activate_after_audit` on `lists` and its subclasses. No other branch's columns leaked in.

- [ ] **Step 4: Report** the branch head, the test count and that the branch is unpushed. Do not push or open a PR without asking.
