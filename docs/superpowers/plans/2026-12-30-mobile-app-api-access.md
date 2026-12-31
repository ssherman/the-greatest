# Mobile App API Access Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let the books mobile app call `/api/v1` signed out (as a per-install guest) and signed in (any account, member or not), without changing what a personal token or an MCP connection can do.

**Architecture:** Every app request carries a Firebase App Check token that Rails verifies against Google's public keys, plus a bearer token: a stateless signed guest pass, or an opaque app token backed by a `sessions` row. `Services::Api::Authenticator` turns those into an `Api::Principal` on two new tiers (`app`, `app_guest`) with fixed scopes. Five new endpoints under `/api/v1/app/` hand out and end those credentials and are described in a third OpenAPI document.

**Tech Stack:** Rails 8, `jwt` 3.4 (already in the Gemfile), `Rails.application.message_verifier`, Minitest + Mocha, `openapi_first`.

**Spec:** `docs/superpowers/specs/2026-12-29-mobile-app-api-access-design.md` (overview: `docs/superpowers/specs/2026-12-29-books-mobile-app-design.md`). Read both before starting.

## Global Constraints

- Run every Rails command from `web-app/`. Work on branch `worktree-books-mobile-app`; never commit to `main`.
- `web-app/config/api/v1/openapi.yaml` (the public contract) does not change.
- No existing test's assertions change. A personal token (`tg_…`), an MCP OAuth token and a request with no credentials behave exactly as before; the unchanged existing suite is the evidence.
- App credentials are accepted on `/api/v1/*` except `/api/v1/admin/*`. They are a 401 on `/api/mcp`, `/api/mcp/admin` and `/api/v1/admin/*`.
- With `config.x.api.app_check_apps` empty, every App Check token is refused. Verification never fails open: no keys means 503.
- Guest scopes are exactly `["books:read"]`. App reader scopes are exactly `["books:read", "books:library:read", "books:library:write"]`, whatever the account's membership or admin role.
- Tokens are never logged and never stored in plain text (SHA-256 digest only, as `Services::Api::Tokens` does).
- Use Rails generators for the migration and the controllers. `bin/rails db:migrate` runs annotaterb; never set `ANNOTATERB_SKIP_ON_DB_TASKS`; never hand-write a schema annotation. The dev database is shared between worktrees: in the annotation diff keep only `sessions.token_digest` and `sessions.client`.
- Inside `Services::Api` and `Api::V1` root-anchor constants (`::Api::Principal`, `::Books::Book`).
- Service results use `Result = Struct.new(:success?, :data, :errors, keyword_init: true)`.
- Minitest 6: `assert_nil`, never `assert_equal nil, x`. Stub every outbound HTTP call. A clean run prints no new warnings.
- Lint with `bundle exec standardrb`. Do not run brakeman.
- Commit after each task with a message ending `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>` (use the implementing model's own name if different). Do not push.

## Review Focus

Conditions the spec implies that are easy to leave untested. Each has a test in the task named.

1. A phone whose clock is a few seconds ahead of the server sends an App Check token with `iat` slightly in the future: it must verify (Task 1).
2. Junk tokens with random `kid` values must not cause one fetch of Google's keys per request (Task 1).
3. A personal token sent with a stray or invalid `X-Firebase-AppCheck` header still works as a personal token (Task 6).
4. A guest pass or app token sent to `/api/mcp` is a 401, never a 500 from the nil user in `Api::McpController#log_request` (Task 6).
5. A reader whose sessions were all destroyed (`user.sessions.destroy_all`) gets a 401 `invalid_token` on the next call, and trading a fresh Firebase token gives a working app token again (Task 8).

---

## File Structure

Create:

- `web-app/app/lib/services/api/app_check.rb`: verifies an App Check token. Nothing else knows the token format.
- `web-app/app/lib/services/api/guest_passes.rb`: issues and verifies guest passes.
- `web-app/app/lib/services/api/app_sessions.rb`: the app-token lifecycle on `Session` rows.
- `web-app/app/lib/services/auth_provider_hint.rb`: the provider hint both `AuthController` and the app endpoint use.
- `web-app/app/controllers/api/v1/app/base_controller.rb`: App-Check-only base for the endpoints that hand out credentials.
- `web-app/app/controllers/api/v1/app/{guests,sessions,sign_in_hints,me,openapi}_controller.rb`
- `web-app/config/api/v1/app_openapi.yaml`
- `web-app/test/support/app_check_token_helper.rb`: really-signed App Check tokens and app request headers for tests.
- Tests mirroring each file above, plus `web-app/test/integration/api/v1/app_contract_coverage_test.rb` and `web-app/test/integration/api/v1/app_access_test.rb`.

Modify:

- `web-app/config/initializers/api.rb`, `web-app/app/models/session.rb`, a new migration.
- `web-app/app/lib/api/principal.rb`, `web-app/app/lib/api/problem.rb`, `web-app/app/lib/api/openapi_document.rb`.
- `web-app/app/lib/services/api/authenticator.rb`, `web-app/app/lib/services/api/rate_limiter.rb`.
- `web-app/app/controllers/concerns/api/authentication.rb`, `web-app/app/controllers/concerns/api/rankings.rb`.
- `web-app/app/controllers/api/v1/base_controller.rb`, `web-app/app/controllers/api/v1/books/base_controller.rb`, `web-app/app/controllers/api/v1/books/discover_books_controller.rb`.
- `web-app/app/controllers/auth_controller.rb`, `web-app/app/views/developers/show.html.erb`, `web-app/config/routes.rb`, `web-app/test/test_helper.rb`, `web-app/test/controllers/developers_controller_test.rb`.
- `docs/features/public-api.md`, `docs/features/authentication.md`, `docs/manifest.yml`.

---

### Task 1: App Check verification

**Files:**
- Create: `web-app/app/lib/services/api/app_check.rb`, `web-app/test/lib/services/api/app_check_test.rb`, `web-app/test/support/app_check_token_helper.rb`
- Modify: `web-app/config/initializers/api.rb`, `web-app/test/test_helper.rb` (require the helper beside `firebase_token_helper`)

**Interfaces:**
- Produces:
  - `Services::Api::AppCheck.verify(token) -> Result`. Success: `data` is `{app_id: String, client: String}`. Failure: `errors` is one of `[:not_configured]`, `[:malformed]`, `[:bad_signature]`, `[:expired]`, `[:wrong_issuer]`, `[:wrong_audience]`, `[:wrong_app]`, `[:keys_unavailable]`.
  - `Services::Api::AppCheck::HEADER = "X-Firebase-AppCheck"`, `JWKS_URL = "https://firebaseappcheck.googleapis.com/v1/jwks"`, `KEY_TTL = 6.hours`, `.reset_key_cache!`.
  - Config: `config.x.api.app_check_project_number = nil`, `config.x.api.app_check_apps = {}` (Firebase app id => `"ios"` or `"android"`), `config.x.api.app_check_enforced = !Rails.env.development?`.
  - `AppCheckTokenHelper.token(overrides = {}, kid:, alg:, typ:, signing_key:)`, `.stub_key_fetch_failure!` (the next key fetch fails), `.expect_key_fetches(n)` (exactly `n` fetches during the test), `.jwks_json`, `.project_number` (`"123456789012"`), `.app_id` (`"1:123456789012:ios:abcdef"`), `.configure!` (sets the two config values and stubs the key fetch; undone in teardown), `.header(overrides = {}) -> {"X-Firebase-AppCheck" => token}`.

- [ ] **Step 1: Write `AppCheckTokenHelper`**, modelled on `test/support/firebase_token_helper.rb`: one RSA key per process, a JWKS document built from it, and the key fetch stubbed the same way that helper stubs Google's certificates. A valid token has header `{"alg" => "RS256", "typ" => "JWT", "kid" => "app-check-test-kid"}` and claims `iss: "https://firebaseappcheck.googleapis.com/123456789012"`, `aud: ["projects/123456789012", "projects/the-greatest-books"]`, `sub: "1:123456789012:ios:abcdef"`, `iat: now`, `exp: now + 3600`.

- [ ] **Step 2: Write the failing tests** in `app_check_test.rb` (`module Services; module Api; class AppCheckTest < ActiveSupport::TestCase`). Each calls `AppCheckTokenHelper.configure!` in setup and `Services::Api::AppCheck.reset_key_cache!` in setup and teardown.

```ruby
test "a valid token verifies and names its app and client" do
  result = AppCheck.verify(AppCheckTokenHelper.token)
  assert result.success?
  assert_equal({app_id: AppCheckTokenHelper.app_id, client: "ios"}, result.data)
end

{
  wrong_issuer: {"iss" => "https://firebaseappcheck.googleapis.com/999"},
  wrong_audience: {"aud" => ["projects/999"]},
  wrong_app: {"sub" => "1:123456789012:ios:someone-else"},
  expired: {"exp" => 10.minutes.ago.to_i}
}.each do |reason, overrides|
  test "refuses a token with #{reason}" do
    assert_equal [reason], AppCheck.verify(AppCheckTokenHelper.token(overrides)).errors
  end
end

test "refuses a token signed by another key" do
  assert_equal [:bad_signature], AppCheck.verify(AppCheckTokenHelper.token(signing_key: OpenSSL::PKey::RSA.new(2048))).errors
end

test "refuses alg none, a non-JWT typ, a non-string and an empty string as malformed" do
  [AppCheckTokenHelper.token(alg: "none"), AppCheckTokenHelper.token(typ: "at+jwt"), nil, "", "not.a.jwt", 12].each do |bad|
    assert_equal [:malformed], AppCheck.verify(bad).errors, bad.inspect
  end
end

test "accepts a token issued a few seconds in the future" do
  assert AppCheck.verify(AppCheckTokenHelper.token("iat" => 30.seconds.from_now.to_i)).success?
end

test "with no apps configured every token is refused" do
  Rails.application.config.x.api.stubs(:app_check_apps).returns({})
  assert_equal [:not_configured], AppCheck.verify(AppCheckTokenHelper.token).errors
end

test "keys that cannot be fetched and are not cached are keys_unavailable" do
  AppCheckTokenHelper.stub_key_fetch_failure!
  assert_equal [:keys_unavailable], AppCheck.verify(AppCheckTokenHelper.token).errors
end

test "a cached key set survives a failed refetch" do
  assert AppCheck.verify(AppCheckTokenHelper.token).success?
  AppCheckTokenHelper.stub_key_fetch_failure!
  assert AppCheck.verify(AppCheckTokenHelper.token).success?
end

test "unknown kids cause at most one key fetch inside the cooldown" do
  AppCheckTokenHelper.expect_key_fetches(1) # the first load; the junk kids arrive inside its cooldown
  AppCheck.verify(AppCheckTokenHelper.token)
  3.times { |i| assert_equal [:bad_signature], AppCheck.verify(AppCheckTokenHelper.token(kid: "junk-#{i}")).errors }
end

test "with enforcement off any non-blank value passes as the ios client" do
  Rails.application.config.x.api.stubs(:app_check_enforced).returns(false)
  assert_equal "ios", AppCheck.verify("anything").data[:client]
  assert_equal [:malformed], AppCheck.verify("").errors
end
```

- [ ] **Step 3: Run** `bin/rails test test/lib/services/api/app_check_test.rb`. Expected: errors, `uninitialized constant Services::Api::AppCheck`.

- [ ] **Step 4: Add the three config lines** to `config/initializers/api.rb` with a comment saying the project number and app ids are public identifiers, set in a later pull request once the iOS app is registered in Firebase.

- [ ] **Step 5: Implement `Services::Api::AppCheck`.** Follow `Services::JwtValidationService` for the shape: an in-process key cache behind a `Monitor`, `KEY_TTL`, an unknown-`kid` refetch gated by a 30-second cooldown, `@last_fetch_at` set before the request, Faraday with `open_timeout = 2` and `timeout = 5`. The algorithm is the constant `RS256`, never read from the token. Do not set `verify_iat` (see the comment in `JwtValidationService`). `aud` passes when the array contains `"projects/#{project_number}"`. An unknown `kid` after the allowed refetch is `:bad_signature`.

- [ ] **Step 6: Run** the test file. Expected: all pass.

- [ ] **Step 7: Commit** (`Add App Check token verification for the mobile app`).

---

### Task 2: Guest passes

**Files:**
- Create: `web-app/app/lib/services/api/guest_passes.rb`, `web-app/test/lib/services/api/guest_passes_test.rb`

**Interfaces:**
- Produces:
  - `Services::Api::GuestPasses::PREFIX = "tgg_"`, `LIFETIME = 90.days`, `PURPOSE = "api.app.guest_pass.v1"`.
  - `.issue(now: Time.current) -> {token: String, install_id: String, expires_at: Time}`
  - `.verify(token, now: Time.current) -> String (install_id) | nil`
  - `.shape?(token) -> Boolean` (starts with `PREFIX`)

- [ ] **Step 1: Write the failing tests.**

```ruby
test "an issued pass verifies to its install id" do
  pass = GuestPasses.issue
  assert pass[:token].start_with?("tgg_")
  assert_match(/\A[0-9a-f]{32}\z/, pass[:install_id])
  assert_equal pass[:install_id], GuestPasses.verify(pass[:token])
  assert_in_delta 90.days.from_now, pass[:expires_at], 5
end

test "two passes have different install ids" do
  assert_not_equal GuestPasses.issue[:install_id], GuestPasses.issue[:install_id]
end

test "an expired pass does not verify" do
  pass = GuestPasses.issue(now: 91.days.ago)
  assert_nil GuestPasses.verify(pass[:token])
end

test "a tampered pass, a foreign token and junk do not verify" do
  token = GuestPasses.issue[:token]
  [token.sub(/.\z/) { |c| (c == "a") ? "b" : "a" }, "tgg_", "tg_#{"m" * 40}", nil, "", "tgg_not-signed"].each do |bad|
    assert_nil GuestPasses.verify(bad), bad.inspect
  end
end

test "a pass contains no whitespace, so it survives an Authorization header" do
  assert_no_match(/\s/, GuestPasses.issue[:token])
end
```

- [ ] **Step 2: Run** `bin/rails test test/lib/services/api/guest_passes_test.rb`. Expected: `uninitialized constant`.

- [ ] **Step 3: Implement.** `Rails.application.message_verifier(PURPOSE)` signs `{"i" => SecureRandom.hex(16)}` with `expires_at:`. The token is `PREFIX` plus the signed message. `verify` rescues the verifier's invalid-signature error and returns nil. Nothing is written to the database.

- [ ] **Step 4: Run** the file. Expected: pass.

- [ ] **Step 5: Commit** (`Add signed guest passes for signed-out app installs`).

---

### Task 3: App sessions

**Files:**
- Create: migration via `bin/rails generate migration AddAppTokenToSessions token_digest:string client:integer`, `web-app/app/lib/services/api/app_sessions.rb`, `web-app/test/lib/services/api/app_sessions_test.rb`
- Modify: `web-app/app/models/session.rb`, `web-app/test/models/session_test.rb`

**Interfaces:**
- Produces:
  - `sessions.token_digest` (string, null, unique index `WHERE token_digest IS NOT NULL`), `sessions.client` (integer, `null: false, default: 0`).
  - `Session`: `enum :client, {web: 0, ios: 1, android: 2}`; `#expired?(now = Time.current)`; `#expires_at` (the earlier of `last_active_at + IDLE_TIMEOUT` and `created_at + MAX_LIFETIME`).
  - `Services::Api::AppSessions::PREFIX = "tga_"`, `SECRET_FORMAT = /\Atga_[A-Za-z0-9]{40}\z/`
  - `.create(user:, client:, ip:, user_agent:) -> {session: Session, secret: String}`
  - `.authenticate(secret) -> Session | nil` (nil for a malformed secret without a query, an unknown digest, or an expired row)
  - `.record_use(session) -> void` (moves `last_active_at` only when it is older than `Session::RENEW_AFTER`, with `update_column`)
  - `.revoke(secret) -> void` (destroys the row if the secret names one; silent otherwise)
  - `.shape?(token) -> Boolean`

- [ ] **Step 1: Edit the generated migration** to the columns above, then run `bin/rails db:migrate`. Check `git diff app/models/session.rb db/schema.rb`: only the two columns and the index may appear.

- [ ] **Step 2: Write the failing tests.** Model test: the enum values, `expired?` true at 91 idle days and at 366 days old, `expires_at` capped by `MAX_LIFETIME`. Service test (use the `regular_user` fixture; check its real name in `test/fixtures/users.yml` first):

```ruby
test "create stores only a digest and returns the secret once" do
  made = AppSessions.create(user: @user, client: "ios", ip: "203.0.113.9", user_agent: "TGB/1.0")
  assert_match AppSessions::SECRET_FORMAT, made[:secret]
  assert_equal Digest::SHA256.hexdigest(made[:secret]), made[:session].token_digest
  assert made[:session].ios?
  assert_equal @user, made[:session].user
end

test "authenticate finds a live session and refuses the rest without raising" do
  made = AppSessions.create(user: @user, client: "ios", ip: nil, user_agent: nil)
  assert_equal made[:session], AppSessions.authenticate(made[:secret])
  [nil, "", "tga_short", "tga_#{"x" * 40}", "tg_#{"m" * 40}"].each { |bad| assert_nil AppSessions.authenticate(bad), bad.inspect }
end

test "a malformed secret never reaches the database" do
  assert_no_queries { AppSessions.authenticate("tga_nope") }
end

test "an idle or over-age session does not authenticate" do
  made = AppSessions.create(user: @user, client: "ios", ip: nil, user_agent: nil)
  made[:session].update_columns(last_active_at: 91.days.ago)
  assert_nil AppSessions.authenticate(made[:secret])
end

test "record_use writes at most once a day" do
  made = AppSessions.create(user: @user, client: "ios", ip: nil, user_agent: nil)
  assert_no_changes -> { made[:session].reload.last_active_at } do
    AppSessions.record_use(made[:session])
  end
  made[:session].update_columns(last_active_at: 2.days.ago)
  AppSessions.record_use(made[:session])
  assert_in_delta Time.current, made[:session].reload.last_active_at, 5
end

test "revoke destroys the row and is silent for a dead or malformed secret" do
  made = AppSessions.create(user: @user, client: "ios", ip: nil, user_agent: nil)
  assert_difference -> { Session.count }, -1 do
    AppSessions.revoke(made[:secret])
  end
  assert_nothing_raised { AppSessions.revoke(made[:secret]); AppSessions.revoke("junk") }
end

test "destroying a user's sessions ends their app session" do
  made = AppSessions.create(user: @user, client: "ios", ip: nil, user_agent: nil)
  @user.sessions.destroy_all
  assert_nil AppSessions.authenticate(made[:secret])
end
```

- [ ] **Step 3: Run** both files. Expected: failures for the missing enum, methods and service.

- [ ] **Step 4: Implement** the model additions (enum and the two predicates only) and `Services::Api::AppSessions`, following `Services::Api::Tokens` for digesting and `secure_compare`.

- [ ] **Step 5: Run** `bin/rails test test/models/session_test.rb test/lib/services/api/app_sessions_test.rb` and the existing `bin/rails test test/controllers/auth_controller_test.rb`. Expected: pass; browser sessions still default to `web`.

- [ ] **Step 6: Commit** (`Add app sessions on the sessions table`), including the migration, `db/schema.rb` and the annotation.

---

### Task 4: Principal, tiers and rate-limit keys

**Files:**
- Modify: `web-app/app/lib/api/principal.rb`, `web-app/app/lib/services/api/rate_limiter.rb`, `web-app/config/initializers/api.rb`
- Test: `web-app/test/lib/services/api/rate_limiter_test.rb`, `web-app/test/lib/api/principal_test.rb` (create if absent)

**Interfaces:**
- Produces:
  - `Api::Principal = Struct.new(:user, :token, :scopes, :tier, :install_id, keyword_init: true)` with `#guest?` (`tier == :app_guest`), `#app?` (`tier` is `:app` or `:app_guest`), and `#token_kind` returning `"guest"`, `"app"`, `"oauth"` or `"personal"`.
  - `Api::Principal::APP_READER_SCOPES = %w[books:read books:library:read books:library:write].freeze`, `APP_GUEST_SCOPES = %w[books:read].freeze`.
  - Config: `rate_limits[:app] = {per_minute: 300, per_day: 30_000}`, `rate_limits[:app_guest] = {per_minute: 300, per_day: 20_000}`, `app_guest_address_per_minute = 6_000`, `app_guest_pass_per_minute = 60`, `app_session_per_minute = 30`, `app_sign_in_hint_per_minute = 20`.
  - `RateLimiter::IP_WINDOWS` gains `app_guest_address`, `app_guest_pass`, `app_session`, `app_sign_in_hint`, each mapped to its config key.
  - `RateLimiter#hit` counter subject: `"app:u:<user id>"` for tier `:app`, `"app:g:<install_id>"` for `:app_guest`, `"u:<user id>"` otherwise (unchanged).

- [ ] **Step 1: Write the failing tests** in `rate_limiter_test.rb`, in the file's existing style (it builds principals and reads the store).

```ruby
test "an app reader counts on its own key, leaving the member key untouched" do
  member = ::Api::Principal.new(user: @user, token: nil, scopes: [], tier: :member)
  app = ::Api::Principal.new(user: @user, token: nil, scopes: [], tier: :app)
  61.times { RateLimiter.hit(app, now: @now) }
  verdict = RateLimiter.hit(member, now: @now)
  assert_equal 59, verdict.minute.remaining
end

test "two guest installs each keep a full allowance" do
  one = ::Api::Principal.new(user: nil, scopes: [], tier: :app_guest, install_id: "a" * 32)
  two = ::Api::Principal.new(user: nil, scopes: [], tier: :app_guest, install_id: "b" * 32)
  300.times { RateLimiter.hit(one, now: @now) }
  assert RateLimiter.hit(one, now: @now).exceeded?
  assert_equal 299, RateLimiter.hit(two, now: @now).minute.remaining
end

test "the app windows count per address and ignore connector ranges" do
  connector_ip = "160.79.104.10"
  verdict = RateLimiter.hit_ip(:app_guest_pass, connector_ip, now: @now)
  assert_equal 60, verdict.minute.limit
  assert_equal 6_000, RateLimiter.hit_ip(:app_guest_address, "203.0.113.9", now: @now).minute.limit
end
```

Principal test: `guest?`, `app?` and `token_kind` for each of the four kinds (`token_kind` is `"app"` when `tier == :app`, `"guest"` when `tier == :app_guest`).

- [ ] **Step 2: Run** the two files. Expected: `KeyError` on `:app`, and `NoMethodError` on `guest?`.

- [ ] **Step 3: Implement.** In `ip_budget`, a connector range applies only when `config.connector_range_per_minute` has the window's key; the four new windows have none, so they always count per address.

- [ ] **Step 4: Run** `bin/rails test test/lib/services/api test/lib/api`. Expected: pass, including every existing limiter test unchanged.

- [ ] **Step 5: Commit** (`Add app tiers and per-install rate-limit keys`).

---

### Task 5: Problem codes for the app

**Files:**
- Modify: `web-app/app/lib/api/problem.rb`, `web-app/app/views/developers/show.html.erb` (the errors table, near line 316), `web-app/test/controllers/developers_controller_test.rb`
- Test: `web-app/test/lib/api/problem_test.rb`

**Interfaces:**
- Produces, in `Api::Problem`:
  - `APP_DEFINITIONS`: `app_check_failed` 401 "App verification failed"; `sign_in_required` 401 "Sign in required"; `invalid_firebase_token` 401 "Invalid sign-in token"; `email_verification_required` 403 "Email verification required"; `ambiguous_account` 409 "Ambiguous account"; `unsupported_provider` 422 "Unsupported sign-in method"; `account_lookup_failed` 503 "Account lookup failed"; `user_creation_failed` 503 "Account creation failed"; `authentication_failed` 503 "Sign-in failed".
  - `DEFINITIONS` keeps exactly its present thirteen entries. `CODES` stays `DEFINITIONS.keys`. New `APP_CODES = APP_DEFINITIONS.keys`.
  - `Problem.new(code)` accepts a code from either hash. `#to_h[:type]` is `"<base>/developers#errors-<code>"` for a public code (unchanged) and `"<base>/api/v1/app/openapi.json"` for an app code.

- [ ] **Step 1: Write the failing tests.**

```ruby
test "the public code list is unchanged" do
  assert_equal %i[unauthenticated invalid_token membership_required insufficient_scope forbidden not_found
    invalid_parameter conflict unprocessable rate_limited search_unavailable bad_gateway service_unavailable],
    Api::Problem::CODES
end

test "an app code has its status and points at the app document" do
  problem = Api::Problem.new(:sign_in_required, detail: "Sign in to use your library.")
  assert_equal 401, problem.status
  assert_equal "sign_in_required", problem.to_h[:code]
  assert problem.to_h[:type].end_with?("/api/v1/app/openapi.json")
end

test "no code is in both lists" do
  assert_empty Api::Problem::CODES & Api::Problem::APP_CODES
end
```

In `developers_controller_test.rb` add (do not change the existing anchor test, which iterates `CODES`):

```ruby
test "app-only problem codes are not on the page" do
  host! host_for(:books)
  get developers_path
  Api::Problem::APP_CODES.each { |code| assert_select "[id=?]", "errors-#{code}", 0 }
end
```

- [ ] **Step 2: Run** `bin/rails test test/lib/api/problem_test.rb test/controllers/developers_controller_test.rb`. Expected: the new tests fail on `APP_CODES`.

- [ ] **Step 3: Implement.** The view keeps iterating `Api::Problem::DEFINITIONS`, so it needs no change unless the constant is restructured; if it is, make the view iterate the public hash.

- [ ] **Step 4: Run** the same two files. Expected: pass.

- [ ] **Step 5: Commit** (`Add app-only API problem codes`).

---

### Task 6: The authenticator recognises app credentials

**Files:**
- Modify: `web-app/app/lib/services/api/authenticator.rb`
- Test: `web-app/test/lib/services/api/authenticator_test.rb`

**Interfaces:**
- Consumes: `AppCheck.verify`, `GuestPasses.verify/.shape?`, `AppSessions.authenticate/.record_use/.shape?`, `Api::Principal` and its two scope constants.
- Produces:
  - `Authenticator::Result` gains `app_verified` (`Struct.new(:success?, :data, :errors, :app_verified, keyword_init: true)`): true when the request carried an App Check token that verified, on success or failure.
  - New failure codes: `:app_check_failed`, `:app_check_unavailable`.
  - `Authenticator.app_path?(path) -> Boolean`: true for `/api/v1/…` except `/api/v1/admin` and below.

Decision order in `call` (the first matching line wins):

1. A dispatched MCP principal: returned as today.
2. The bearer value matches `Tokens::SECRET_FORMAT`: the personal-token path, exactly as today. App Check is not read.
3. `app_path?` and (the App Check header is present, or the bearer has the guest or app-token shape):
   - header absent: `:app_check_failed`.
   - `AppCheck.verify` fails with `:keys_unavailable`: `:app_check_unavailable`. Any other failure: `:app_check_failed`, and log `event=api_app_check_refused reason=<reason>` (never the token).
   - no bearer: `:unauthenticated`, `app_verified: true`.
   - guest-pass shape: `GuestPasses.verify` nil is `:invalid_token`; otherwise a principal with `user: nil, token: nil, scopes: APP_GUEST_SCOPES, tier: :app_guest, install_id:`.
   - app-token shape: `AppSessions.authenticate` nil is `:invalid_token`; otherwise `record_use` and a principal with `user: session.user, token: session, scopes: APP_READER_SCOPES, tier: :app`.
   - any other bearer: `:invalid_token`.
   - every result from this branch after verification succeeds carries `app_verified: true`.
4. Otherwise today's path: blank header `:unauthenticated`, then the OAuth lookup.

- [ ] **Step 1: Write the failing tests**, using `AppCheckTokenHelper.configure!` and a request built the way the file's existing tests build one. Cover, each as its own test:

```ruby
# path: "/api/v1/books" unless stated
"app check + guest pass -> guest principal"            # tier :app_guest, user nil, scopes ["books:read"], install_id matches, app_verified true
"app check + app token -> app reader"                  # tier :app, scopes == APP_READER_SCOPES, token is the Session
"an admin's app token still carries only the three reader scopes"
"a non-member's app token carries the three reader scopes"   # no :membership_required
"app token without an App Check header -> :app_check_failed"
"guest pass with a failing App Check token -> :app_check_failed, app_verified false"
"App Check keys unavailable -> :app_check_unavailable"
"valid app check and no bearer -> :unauthenticated with app_verified true"
"valid app check + expired app token -> :invalid_token with app_verified true"
"personal token + an invalid X-Firebase-AppCheck header -> the personal principal, tier :member"   # Review Focus 3
"guest pass on /api/mcp -> :invalid_token"             # Review Focus 4
"app token on /api/mcp/admin and on /api/v1/admin/books -> :invalid_token"
"app check header alone on /api/mcp -> :unauthenticated with app_verified false"
"an app token's last_active_at slides when it is more than a day old"
```

`Authenticator.app_path?`: true for `/api/v1/books`, `/api/v1/app/me`, `/api/v1/my/lists`; false for `/api/v1/admin`, `/api/v1/admin/books`, `/api/mcp`, `/api/mcp/admin`, `/api/v10/x`.

- [ ] **Step 2: Run** `bin/rails test test/lib/services/api/authenticator_test.rb`. Expected: the new tests fail; the existing ones pass.

- [ ] **Step 3: Implement** the order above.

- [ ] **Step 4: Run** the file. Expected: all pass, existing tests untouched.

- [ ] **Step 5: Commit** (`Authenticate app guests and app readers`).

---

### Task 7: Request handling for app principals

**Files:**
- Modify: `web-app/app/controllers/concerns/api/authentication.rb`, `web-app/app/controllers/api/v1/base_controller.rb`, `web-app/app/controllers/api/v1/books/base_controller.rb`, `web-app/app/controllers/concerns/api/rankings.rb`, `web-app/app/controllers/api/v1/books/discover_books_controller.rb`
- Modify: `web-app/test/support/app_check_token_helper.rb`
- Test: `web-app/test/integration/api/v1/app_access_test.rb` (create)

**Interfaces:**
- Consumes: Task 6's `Result#app_verified` and failure codes; Task 4's IP windows; Task 5's problem codes.
- Produces:
  - `AppCheckTokenHelper.guest_headers(ip: nil) -> Hash` (a valid App Check header plus `Authorization: Bearer <fresh guest pass>`), `.reader_headers(user) -> Hash` (App Check plus a fresh app token for `user`).
  - `Api::V1::BaseController#require_reader!` (private): renders `sign_in_required` (401, detail "Sign in to use this.") when `current_principal.user` is nil.

Behaviour to build:

- `authenticate!`:
  - The pre-lookup refusal (`peek_unauthenticated` exceeded) is skipped when the request is on an app path and has an App Check header. For such a request the authenticator runs first; if its result is not `app_verified` and the address is over the failure window, answer the 429 as the connector-range branch does today.
  - Success with a guest principal: `hit_ip(:app_guest_address, visitor_ip)`; when exceeded, apply the headers and render the 429.
  - Failure with `app_verified`: count on `:app_guest_address` instead of the unauthenticated window; 429 when exceeded.
  - Failure without `app_verified`: today's `hit_unauthenticated`.
  - `:app_check_failed` renders that problem (detail "This request could not be verified as coming from the app."), no `WWW-Authenticate`. `:app_check_unavailable` renders `service_unavailable`.
  - `ErrorTracking.identify` is called only when the principal has a user.
- `require_scope!`: a guest lacking the scope gets `sign_in_required` (401), not `insufficient_scope`. Everyone else is unchanged.
- `addressable_configurations`: with no user, only active global (non-hidden) and shared rankings.
- `Api::Rankings` (the `ranking_user` concern): `before_action :require_reader!`.
- Discover: `hide_read=true` from a guest is `sign_in_required`, checked in the controller before the search runs.

- [ ] **Step 1: Write the failing integration tests** (`host! host_for(:books)`; `AppCheckTokenHelper.configure!` in setup). Check real fixture names before use.

```ruby
test "a guest reads the catalogue" do
  get "/api/v1/books", headers: AppCheckTokenHelper.guest_headers
  assert_response :success
  assert_equal "300", response.headers["X-RateLimit-Limit"]
end

test "a non-member reader reads the catalogue and their library" do
  headers = AppCheckTokenHelper.reader_headers(users(:regular_user))
  get "/api/v1/books", headers: headers
  assert_response :success
  get "/api/v1/my/lists", headers: headers
  assert_response :success
end

test "a guest is told to sign in for the library, their rankings and hide_read" do
  ["/api/v1/my/lists", "/api/v1/my/ranking_configurations", "/api/v1/discover/books?hide_read=true"].each do |path|
    get path, headers: AppCheckTokenHelper.guest_headers
    assert_response :unauthorized, path
    assert_equal "sign_in_required", response.parsed_body["code"], path
  end
end

test "a guest sees a global ranking and a shared one, and a private one is a 404" do
  # global: ranking_configurations(:books_global); pick or create a shared and a private user ranking
end

test "an app reader cannot create a ranking" do
  post "/api/v1/my/ranking_configurations", params: {name: "x"}, headers: AppCheckTokenHelper.reader_headers(users(:regular_user)), as: :json
  assert_response :forbidden
  assert_equal "insufficient_scope", response.parsed_body["code"]
end

test "a bad App Check token is app_check_failed and never a guest" do
  get "/api/v1/books", headers: AppCheckTokenHelper.header("sub" => "1:1:ios:other").merge("Authorization" => "Bearer #{Services::Api::GuestPasses.issue[:token]}")
  assert_response :unauthorized
  assert_equal "app_check_failed", response.parsed_body["code"]
end

test "missing keys answer 503" do
  Services::Api::AppCheck.reset_key_cache!
  AppCheckTokenHelper.stub_key_fetch_failure!
  get "/api/v1/books", headers: AppCheckTokenHelper.guest_headers
  assert_response :service_unavailable
end

test "two installs behind one address each keep their own allowance" do
  one = AppCheckTokenHelper.guest_headers
  two = AppCheckTokenHelper.guest_headers
  300.times { get "/api/v1/books?per_page=1", headers: one }
  get "/api/v1/books?per_page=1", headers: one
  assert_response :too_many_requests
  get "/api/v1/books?per_page=1", headers: two
  assert_response :success
end

test "an address over the failure window still serves a valid app request" do
  window = Services::Api::RateLimiter::Window.new(limit: 60, remaining: 0, reset_at: 30.seconds.from_now, exceeded: true)
  Services::Api::RateLimiter.stubs(:peek_unauthenticated).returns(Services::Api::RateLimiter::Verdict.new(minute: window, day: nil))
  get "/api/v1/books", headers: AppCheckTokenHelper.guest_headers
  assert_response :success
end

test "an expired app token counts on the guest address window, not the failure window" do
  Services::Api::RateLimiter.expects(:hit_unauthenticated).never
  get "/api/v1/books", headers: AppCheckTokenHelper.header.merge("Authorization" => "Bearer tga_#{"x" * 40}")
  assert_response :unauthorized
  assert_equal "invalid_token", response.parsed_body["code"]
end

test "the guest address ceiling answers 429 with Retry-After" do
  Rails.application.config.x.api.stubs(:app_guest_address_per_minute).returns(2)
  3.times { get "/api/v1/books?per_page=1", headers: AppCheckTokenHelper.guest_headers }
  assert_response :too_many_requests
  assert response.headers["Retry-After"].present?
end

test "a guest pass on /api/mcp is a 401" do
  post "/api/mcp", params: {jsonrpc: "2.0", id: 1, method: "tools/list"}, headers: AppCheckTokenHelper.guest_headers, as: :json
  assert_response :unauthorized
end

test "a guest request does not identify a user to error tracking" do
  ErrorTracking.expects(:identify).never
  get "/api/v1/books", headers: AppCheckTokenHelper.guest_headers
end
```

The 300-request test is slow; if it exceeds a few seconds, lower the tier for that test by stubbing `config.x.api.rate_limits` to `{app_guest: {per_minute: 3, per_day: 100}}` merged over the real hash, and loop 3 times.

- [ ] **Step 2: Run** `bin/rails test test/integration/api/v1/app_access_test.rb`. Expected: failures (500s from the nil user, 403 where 401 is wanted).

- [ ] **Step 3: Implement** the behaviour list above. If the library endpoints refuse a non-member reader for a reason other than scope, stop and report it: the spec says any account gets its library in the app, and that would be a second membership check the spec did not know about.

- [ ] **Step 4: Run** the new file, then `bin/rails test test/integration/api test/controllers/api test/lib/services/api`. Expected: all pass with no existing test edited.

- [ ] **Step 5: Commit** (`Serve app guests and readers on the books API`).

---

### Task 8: The app endpoints

**Files:**
- Create with `bin/rails generate controller` (pass `--skip-routes --no-helper --no-assets --skip-template-engine`): `api/v1/app/base`, `api/v1/app/guests`, `api/v1/app/sessions`, `api/v1/app/sign_in_hints`, `api/v1/app/me`. Delete the generated functional-test stubs you do not use; the tests below are integration tests.
- Create: `web-app/app/lib/services/auth_provider_hint.rb`, `web-app/test/lib/services/auth_provider_hint_test.rb`, `web-app/test/integration/api/v1/app/{guests,sessions,sign_in_hints,me}_test.rb`
- Modify: `web-app/config/routes.rb` (inside `namespace :v1`, beside `namespace :admin`, outside `scope module: :books`), `web-app/app/controllers/auth_controller.rb`

**Interfaces:**
- Consumes: everything above; `Services::AuthenticationService.call(auth_token:, project_id:, signup_domain:)`, which returns `{success:, user:, error:, error_code:}`.
- Produces:
  - `Services::AuthProviderHint.call(email) -> {provider: String, label: String} | nil`. `AuthController#check_provider` calls it and keeps its exact JSON.
  - `Api::V1::App::BaseController < ActionController::API`: includes `CurrentDomain`, `Cacheable`, `VisitorIp`, `::Api::ErrorRendering`; `before_action :prevent_caching`, then `:verify_app_check!` (renders `app_check_failed` or `service_unavailable`; sets `@app_client`); private `bearer_secret` and `enforce_ip_window!(window)` (hits `RateLimiter.hit_ip`, renders the 429 with headers when exceeded).
  - Routes and bodies (all JSON, envelope `{"data": …}`):

    | Route | Controller | Success |
    | --- | --- | --- |
    | `POST /api/v1/app/guest` | `guests#create` | 201 `{data: {token, expires_at}}`; window `:app_guest_pass` |
    | `POST /api/v1/app/session` | `sessions#create` | 201 `{data: {token, expires_at, user: {id, name, email, provider}}}`; window `:app_session` |
    | `DELETE /api/v1/app/session` | `sessions#destroy` | 204, also for a dead, malformed or absent bearer |
    | `POST /api/v1/app/sign_in_hint` | `sign_in_hints#create` | 200 `{data: {provider, label}}` or `{data: null}`; window `:app_sign_in_hint` |
    | `GET /api/v1/app/me` | `me#show` | 200 `{data: {id, name, email, provider}}` |

  - `MeController < ::Api::V1::BaseController`, `require_scope "books:read"`, `before_action :require_reader!`.
  - `sessions#create` body: `{"firebase_id_token": "<jwt>"}`. Missing or not a string: `invalid_parameter` naming `firebase_id_token`. It calls `AuthenticationService` with `project_id: Rails.application.config.x.firebase_project_id` and `signup_domain: request.host`, then `AppSessions.create(user:, client: @app_client, ip: visitor_ip, user_agent: request.user_agent)`.
  - `error_code` to problem: `:invalid_token` -> `invalid_firebase_token`; the other six map to the app problem of the same name (Task 5). An unknown `error_code` is `authentication_failed`.
  - `sign_in_hints#create` body: `{"email": "<address>"}`, required, at most 254 characters, else `invalid_parameter`.
  - Log lines: `event=api_app_session_created user_id=<id> client=<client> provider=<external_provider>` and `event=api_app_session_ended user_id=<id> client=<client>` (the second only when a row was destroyed).

- [ ] **Step 1: Write the failing tests.** `AuthProviderHintTest`: a Google account's email gives `{provider: "google", label: "Google"}` (read the label from `Services::AuthProviderRegistry`), a password account gives nil, an unknown address gives nil, case is ignored, blank is nil. Integration tests, each with `AppCheckTokenHelper.configure!`; build Firebase ID tokens with `FirebaseTokenHelper.token` the way `test/controllers/auth_controller_test.rb` does.

```ruby
# guests_test.rb
"POST /api/v1/app/guest with App Check returns a pass that then reads /api/v1/books"
"without App Check it is app_check_failed (401)"
"the 61st pass in a minute from one address is a 429 with Retry-After"

# sessions_test.rb
"a valid Firebase token returns an app token, its expiry and the user, and the token then reads /api/v1/my/lists"
"it creates one ios Session row with a digest and never the token"
"a first-time Firebase user is created, with signup_domain from the host"   # assert_difference User.count
"each AuthenticationService error_code maps to its problem"   # stub the service per code; assert status and code for all seven
"a missing firebase_id_token is invalid_parameter"
"the 31st sign-in in a minute from one address is a 429"
"DELETE ends the session: the token is then a 401 invalid_token"
"DELETE with a dead token, a malformed token and no bearer is a 204"
"DELETE without App Check is app_check_failed"
"after user.sessions.destroy_all the token is 401 invalid_token, and a fresh Firebase token signs in again"   # Review Focus 5
"sign-in writes event=api_app_session_created without the token"   # assert the logged line does not include the secret

# sign_in_hints_test.rb
"a Google account's email answers its provider and label"
"a password account and an unknown address both answer data: null"
"a blank or over-long email is invalid_parameter"
"the 21st hint in a minute from one address is a 429"

# me_test.rb
"an app reader gets their id, name, email and provider"
"a guest gets sign_in_required"
"a member's personal token is refused"   # see the note below
```

Note on the last test: `GET /api/v1/app/me` is for the app. A personal token holding `books:read` would pass `require_scope`. Add `before_action :require_app_principal!` to `MeController` that renders `forbidden` unless `current_principal.app?`, and assert a 403 `forbidden` here.

- [ ] **Step 2: Run** `bin/rails test test/integration/api/v1/app test/lib/services/auth_provider_hint_test.rb`. Expected: routing errors and `uninitialized constant`.

- [ ] **Step 3: Implement** the service, the routes and the five controllers. Move the lookup in `AuthController#check_provider` into `Services::AuthProviderHint` without changing that action's responses.

- [ ] **Step 4: Run** the new tests and `bin/rails test test/controllers/auth_controller_test.rb`. Expected: pass; the existing `check_provider` tests are unedited.

- [ ] **Step 5: Commit** (`Add the app's guest, session, sign-in hint and me endpoints`).

---

### Task 9: The app contract

**Files:**
- Create: `web-app/config/api/v1/app_openapi.yaml`, `web-app/app/controllers/api/v1/app/openapi_controller.rb` (generator, as in Task 8), `web-app/test/integration/api/v1/app_contract_coverage_test.rb`
- Modify: `web-app/app/lib/api/openapi_document.rb` (`PATHS[:app]`), `web-app/test/test_helper.rb` (`test.register(…app_openapi.yaml, as: :app)`), `web-app/config/routes.rb`

**Interfaces:**
- Produces: `GET /api/v1/app/openapi.json`, served by a controller shaped like `Api::V1::OpenapiController` (no credentials, `expires_in 1.hour, public: true`, the shared per-IP window, `document: :app`).
- The document: OpenAPI 3.1.0, title "The Greatest API (mobile app)", every path item `x-domain: books`. `components.securitySchemes`: `appCheck` (`type: apiKey`, `in: header`, `name: X-Firebase-AppCheck`) and `bearerAuth` (`type: http`, `scheme: bearer`). Its `info.description` states, in prose, that the books operations of the public document accept the same two credentials, the two scope sets, and that app credentials are refused on the admin and MCP endpoints. One operation per route in Task 8 plus `getAppOpenapi`: `createAppGuest`, `createAppSession`, `deleteAppSession`, `createAppSignInHint`, `getAppMe`. Each documents every status it can answer (201/200/204, 400, 401, 403, 409, 422, 429, 503 as applicable) with the problem schema and the rate-limit headers, copied in shape from `admin_openapi.yaml`.

Do not add `:app` to `OperationScopeContractTest` or to anything in `app/lib/mcp`: `Api::OpenapiDocument::Operation#scope` raises on an operation with two security requirements, and those consumers read only `:public` and `:admin`.

- [ ] **Step 1: Write `AppContractCoverageTest`** as a twin of `AdminContractCoverageTest`: an `EXERCISES` map from `[method, path, status]` to a lambda, a test that every documented response has an exercise and every exercise is documented, and one generated test per entry asserting conformance with `api: :app`. Entries use `AppCheckTokenHelper` headers; the sign-in error statuses stub `Services::AuthenticationService.call`.

- [ ] **Step 2: Run** `bin/rails test test/integration/api/v1/app_contract_coverage_test.rb`. Expected: fails to load the missing document.

- [ ] **Step 3: Write the document, the controller and the route.**

- [ ] **Step 4: Run** that file plus `bin/rails test test/integration/api/v1 test/lib/api test/lib/mcp`. Expected: pass; the public and admin coverage tests and the MCP catalogue tests are unchanged.

- [ ] **Step 5: Commit** (`Add the mobile app OpenAPI document`).

---

### Task 10: Docs and the full check

**Files:**
- Modify: `docs/features/public-api.md`, `docs/features/authentication.md`, `docs/manifest.yml`

- [ ] **Step 1: Add an "App access" section to `docs/features/public-api.md`**, in the file's existing voice: the two credentials and the table from the spec, the two tiers and their separate counters, guest passes, the per-address windows, the path rule (`/api/v1` only, never admin or MCP), the five endpoints, the app document and why the public document is unchanged, the config keys, and that everything is inert until `app_check_apps` is filled. Add the app sessions paragraph to the Sessions section of `docs/features/authentication.md`. Update both entries' summaries in `docs/manifest.yml`.

- [ ] **Step 2: Run the whole suite and the linters** from `web-app/`:

```bash
bin/rails test
bundle exec standardrb
CI=1 bin/rails zeitwerk:check
```

Expected: 0 failures, 0 errors, no new warning lines; standardrb reports no offenses; zeitwerk reports all is good. `test/lint/docs_manifest_test.rb` passes.

- [ ] **Step 3: Check inertness by hand.** With the shipped config (`app_check_apps` empty) confirm in a test or `bin/rails runner` that `Services::Api::AppCheck.verify("x").errors == [:not_configured]` in the production setting (`app_check_enforced` true).

- [ ] **Step 4: Commit** (`Document app access to the API`). Do not push; report the branch as unpushed.
