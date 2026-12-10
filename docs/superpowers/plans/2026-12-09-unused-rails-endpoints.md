# Remove two unused Rails endpoints Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The framework's direct-upload and disk-upload endpoints answer 404 everywhere, Action Cable is not loaded, and `websocket-driver` is on 0.9.2+.

**Architecture:** Two routes at the top of `config/routes.rb` answer 404 for the upload paths; the app's routes file is drawn before activestorage's, so they match first. Action Cable goes by dropping its railtie require; turbo-rails already handles an app without it.

**Tech Stack:** Rails 8.1, Active Storage, Minitest integration tests.

**Spec:** `docs/superpowers/specs/2026-12-09-unused-rails-endpoints-design.md`

## Global Constraints

- All Rails commands run from `web-app/`.
- Code, comments, test names, commits and the PR describe the change only: what is switched off, and that the app does not use it.
- PR title: `Remove two unused Rails endpoints (direct uploads, Action Cable)`.
- Routes the app uses must keep working: blob and representation proxy routes, the blob redirect route, and the disk service's `GET` route.
- Commit messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. A proxied blob URL for an admin-uploaded image must still serve its bytes (Task 1 control test).
2. The disk service's `GET` route must still serve stored files: the blob redirect route lands there in test (Task 1 control test follows the redirect).
3. The block must hold on every site host, not just music: the routes sit outside every host constraint (Task 1 tests music and books hosts).
4. Production eager loading must still work without Action Cable, since turbo-rails ships `app/channels` (Task 2 runs `CI=1 bin/rails zeitwerk:check`).
5. A disk upload with a *valid* token must be refused; a garbage token already gets 404 from Rails, so a test using one proves nothing (Task 1 builds a real token).

---

### Task 1: Direct-upload and disk-upload endpoints answer 404

**Files:**
- Create: `web-app/test/integration/unused_framework_endpoints_test.rb`
- Modify: `web-app/config/routes.rb` (top of the `draw` block, before any host constraint)

**Interfaces:**
- Produces: test class `UnusedFrameworkEndpointsTest < ActionDispatch::IntegrationTest`, which Task 2 adds a test to.

- [ ] **Step 1: Write the failing tests**

Helper in the class: `direct_upload_params` returning `{blob: {filename: "file.txt", byte_size: 4, checksum: Digest::MD5.base64digest("data"), content_type: "text/plain"}}`. Default `setup { host! Rails.application.config.domains[:music] }`.

- `test "direct uploads are not routed"`: no sign-in; `assert_no_difference("ActiveStorage::Blob.count") { post "/rails/active_storage/direct_uploads", params: direct_upload_params, as: :json }`; `assert_response :not_found`.
- `test "direct uploads are not routed on the books host"`: same, after `host! Rails.application.config.domains[:books]`.
- `test "direct uploads are not routed for a signed-in reader"`: `sign_in_as(users(:regular_user), stub_auth: true)`, same assertions.
- `test "disk uploads are not routed"`: create `blob = ActiveStorage::Blob.create_before_direct_upload!(filename: "file.txt", byte_size: 4, checksum: Digest::MD5.base64digest("data"), content_type: "text/plain")`; set `ActiveStorage::Current.url_options = {host: Rails.application.config.domains[:music]}` so the disk service can build a URL; `put URI(blob.service_url_for_direct_upload).path, params: "data", headers: blob.service_headers_for_direct_upload`; `assert_response :not_found`; `refute blob.service.exist?(blob.key)`. Today this answers 204 and writes the file.
- `test "an admin image upload still stores and serves the file"`: `sign_in_as(users(:admin_user), stub_auth: true)`; `post admin_artist_images_path(music_artists(:david_bowie)), params: {image: {file: fixture_file_upload("test_image.png", "image/png"), notes: "upload", primary: false}}` inside `assert_difference("Image.count", 1)`; then `file = Image.order(:id).last.file`; `get rails_storage_proxy_path(file)` → `assert_response :success` and `assert_equal File.binread(file_fixture("test_image.png")), response.body`; then `get rails_blob_path(file, only_path: true)` (redirect route), `follow_redirect!`, `assert_response :success` (this lands on the disk `GET` route).

- [ ] **Step 2: Run the tests and confirm the right ones fail**

Run: `bin/rails test test/integration/unused_framework_endpoints_test.rb`
Expected: the three direct-upload tests fail (status 200, blob count +1), the disk test fails (204, file exists); the admin control test passes.

- [ ] **Step 3: Add the 404 routes in `config/routes.rb`**

At the top of the `draw` block, outside any constraint, with a one-line comment that the app uploads through its own controllers so these framework endpoints are switched off:

```ruby
scope ActiveStorage.routes_prefix do
  match "direct_uploads", to: ->(_env) { [404, {"content-type" => "text/plain"}, ["Not Found"]] }, via: :all
  put "disk/:encoded_token", to: ->(_env) { [404, {"content-type" => "text/plain"}, ["Not Found"]] }
end
```

Share the responder through a local (e.g. `not_found = ->(_env) { ... }`) rather than repeating it. Only `PUT` on `disk/`: the disk `GET` route must stay.

- [ ] **Step 4: Run the tests and confirm all pass**

Run: `bin/rails test test/integration/unused_framework_endpoints_test.rb test/controllers/admin/images_controller_test.rb`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add web-app/test/integration/unused_framework_endpoints_test.rb web-app/config/routes.rb
git commit -m "Stop routing the framework's direct-upload endpoints

The app uploads through its own controllers and never calls them.

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

### Task 2: Drop Action Cable and update websocket-driver

**Files:**
- Modify: `web-app/test/integration/unused_framework_endpoints_test.rb`
- Modify: `web-app/config/application.rb:14` (remove `require "action_cable/engine"`)
- Delete: `web-app/config/cable.yml`
- Modify: `web-app/config/environments/development.rb:66` (remove the commented `config.action_cable` line and any comment that only introduces it)
- Modify: `web-app/Gemfile.lock` (via bundler only)

**Interfaces:**
- Consumes: `UnusedFrameworkEndpointsTest` from Task 1.

- [ ] **Step 1: Write the failing test**

`test "Action Cable is not mounted"`: `mounted = Rails.application.routes.routes.select(&:internal).map { |r| r.path.spec.to_s }.grep(/cable/)`; `assert_empty mounted`.

- [ ] **Step 2: Run it and confirm it fails**

Run: `bin/rails test test/integration/unused_framework_endpoints_test.rb -n "/Action Cable/"`
Expected: FAIL, listing `/cable`.

- [ ] **Step 3: Remove the require, `cable.yml`, and the dev comment**

First confirm nothing else needs it: `grep -rn "ActionCable\|action_cable\|turbo_stream_from\|cable.yml" app config lib test bin docs --exclude-dir=builds` should show only `app/javascript/turbo.js` and `test/lint/turbo_cable_test.rb` comments (which stay; they already say the app uses no cable) plus the lines this step removes. Any other hit: stop and report.

- [ ] **Step 4: Run it and confirm it passes, and that eager loading still works**

Run: `bin/rails test test/integration/unused_framework_endpoints_test.rb` → all pass.
Run: `CI=1 bin/rails zeitwerk:check` → `All is good!`.
Run: `RAILS_ENV=production SECRET_KEY_BASE_DUMMY=1 bin/rails runner 'Rails.application.eager_load!; puts :ok'` → `ok`. If production boot needs env vars this checkout lacks, record the error text and rely on the zeitwerk check.

- [ ] **Step 5: Update websocket-driver**

Run: `bundle update websocket-driver --conservative`, then `grep -n "websocket-driver (" Gemfile.lock` → `0.9.2` or later, and `git diff --stat Gemfile.lock` → only the websocket-driver lines change.

- [ ] **Step 6: Commit**

```bash
git add -A web-app/config web-app/test web-app/Gemfile.lock
git commit -m "Remove Action Cable, which the app does not use; update websocket-driver

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

### Finish

- [ ] `bin/rails test` green with no new warning lines; `bundle exec standardrb` clean.
- [ ] E2E: `yarn build:all`, start `bin/rails server` from this worktree, confirm port 3000 belongs to this worktree (AGENTS.md snippet), then `yarn test:e2e e2e/tests/books/admin/news.spec.ts e2e/tests/books/account/goodreads-import.spec.ts`. Both upload files through app controllers. If another checkout holds port 3000, stop and tell Shane.
- [ ] Run `/security-review` on the branch.
- [ ] Push and open the PR with the title above. Body in substance: the app uploads through its own admin controllers and uses no cable, so the framework's direct-upload routes and the Action Cable mount are switched off, and `websocket-driver` is updated.
