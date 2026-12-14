# Deterministic Account Selection at Sign-in Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Sign-in picks among several `users` rows sharing one `auth_uid` by a stated rule or refuses; a one-off task corrects rows holding another person's uid; the legacy sync stops inserting shared uids.

**Architecture:** `UserAuthenticationService#find_user` gains a multi-row branch that filters by the trusted resolved email, then by most recent sign-in, else raises `AmbiguousAccount`, which `AuthenticationService` maps to an error code. A new `Services::SharedAuthUidCleanup` (dry run by default) uses `Services::FirebaseAccountLookup` to decide each different-person group; a rake task wraps it. `BooksMigration::UserMigrator` blanks a shared uid before its batch upsert.

**Tech Stack:** Rails 8, Minitest + fixtures + Mocha, rake.

**Spec:** `docs/superpowers/specs/2026-12-13-signin-account-selection-design.md`

All paths below are relative to `web-app/` unless they start with `docs/`.

## Global Constraints

- The tie-break uses only the service's existing memoised `email` AND `email_trusted?`. Never a client-supplied value.
- A uid matching exactly one row behaves exactly as today, including never calling the email resolver.
- Same-person tie-break order: `last_sign_in_at DESC NULLS LAST, id ASC`.
- Error code `:ambiguous_account`; message exactly: `"We couldn't sign you in to your account. Please contact us."`
- Logs and task output never contain email addresses; a uid appears only as its first 6 characters.
- Cleanup is dry run unless `APPLY=1`.
- PR/commit text describes "deterministic account selection at sign-in"; it does not describe affected accounts or how to reach another account. (Public repo.)
- Lint with `bundle exec standardrb`; no brakeman. Run every command from `web-app/`.

## Review Focus

1. A shared uid where the trusted email matches **none** of the rows (e.g. the true owner's row was never synced): must refuse, never fall through to the email-link path or to creating a new row. Test in Task 1.
2. A shared uid with an **untrusted** sign-in (a password sign-in whose address is not verified): must refuse even when the address matches one of the rows. Test in Task 1.
3. A Firebase lookup that **raises** during cleanup: that group is reported inconclusive and the run continues with the rest. Test in Task 2.
4. A cleanup group containing a **blank-email** row: inconclusive, untouched (an email-less X owner could be the real one). Test in Task 2.
5. Two **new** legacy rows in the **same sync batch** sharing a uid: both inserted with a blank uid (neither can be told apart). Test in Task 3.

---

### Task 1: Sign-in selects deterministically or refuses

**Files:**
- Modify: `app/lib/services/user_authentication_service.rb` (`find_user`, new error class, class comment's lookup-order list step 1)
- Modify: `app/lib/services/authentication_service.rb` (rescue clause above the catch-all)
- Modify: `app/javascript/controllers/authentication_controller.js` only if `handleAuthError` would not already show `event.detail.error` for an unknown code (read it; the expected result is no change)
- Test: `test/lib/services/user_authentication_service_test.rb`, `test/lib/services/authentication_service_test.rb`

**Interfaces:**
- Produces: `Services::UserAuthenticationService::AmbiguousAccount < StandardError`; `AuthenticationService.call` returns `{success: false, error: "We couldn't sign you in to your account. Please contact us.", error_code: :ambiguous_account}` for it.

- [ ] **Step 1: Write the failing service tests** (in a new `# --- Several rows share the uid ---` section; build the second row with `users(:google_user).update_columns(auth_uid: "shared-uid")` and `users(:password_user).update_columns(auth_uid: "shared-uid")`)

```ruby
test "a shared uid picks the row whose email matches the trusted address" do
  # rows A (googleuser@example.com) and B (passworduser@example.com) share "shared-uid"
  user = call(user_id: "shared-uid", email: "passworduser@example.com", email_trusted: true, provider: "google")
  assert_equal users(:password_user).id, user.id
end

test "a shared uid with the same email on several rows takes the most recently signed in" do
  # both rows: email "same@example.com"; google_user last_sign_in_at 1.day.ago, password_user 1.year.ago
  user = call(user_id: "shared-uid", email: "same@example.com", email_trusted: true, provider: "google")
  assert_equal users(:google_user).id, user.id
end

test "a shared uid whose trusted email matches no row refuses" do
  assert_raises(Services::UserAuthenticationService::AmbiguousAccount) do
    call(user_id: "shared-uid", email: "someone.else@example.com", email_trusted: true, provider: "google")
  end
end

test "a shared uid with an untrusted email refuses even when it matches a row" do
  assert_raises(Services::UserAuthenticationService::AmbiguousAccount) do
    call(user_id: "shared-uid", email: "passworduser@example.com", email_trusted: false, email_verified: false, provider: "password")
  end
end

test "a shared uid with no email refuses" do
  assert_raises(Services::UserAuthenticationService::AmbiguousAccount) do
    call(user_id: "shared-uid", email: nil, provider: "google")
  end
end

test "a shared uid refusal creates no user and changes no row" do
  assert_no_difference -> { User.count } do
    assert_raises(Services::UserAuthenticationService::AmbiguousAccount) do
      call(user_id: "shared-uid", email: "someone.else@example.com", email_trusted: true, provider: "google")
    end
  end
  assert_equal "googleuser@example.com", users(:google_user).reload.email
end

test "a shared uid resolves the email exactly once" do
  resolver = mock
  resolver.expects(:call).once.returns("passworduser@example.com")
  user = Services::UserAuthenticationService.call(
    provider_data: provider_data(user_id: "shared-uid", email: nil, provider: "google", email_trusted: true),
    email_resolver: resolver
  )
  assert_equal users(:password_user).id, user.id
end
```

- [ ] **Step 2: Write the failing AuthenticationService test** in `authentication_service_test.rb`: two fixture rows share `"uid-shared"`; stub `Services::FirebaseAccountLookup.call` to return `[{"providerId" => "google.com", "email" => "nobody@example.com"}]`; a token with `"sub" => "uid-shared"`, `"firebase" => {"sign_in_provider" => "google.com"}`. Assert `refute result[:success]`, `assert_equal :ambiguous_account, result[:error_code]`, `assert_equal "We couldn't sign you in to your account. Please contact us.", result[:error]`.

- [ ] **Step 3: Run to verify they fail**

Run: `bin/rails test test/lib/services/user_authentication_service_test.rb test/lib/services/authentication_service_test.rb`
Expected: the new tests FAIL (NameError on `AmbiguousAccount`, wrong row picked); all existing tests pass.

- [ ] **Step 4: Implement.** In `find_user`, replace `User.person.find_by(auth_uid: uid)` with `User.person.where(auth_uid: uid).order(:id).to_a`; one row → return it; several → `select_among(rows)` (private), which applies the Global Constraints rule and raises `AmbiguousAccount, "uid #{uid.to_s[0, 6]} matches #{rows.size} accounts"`. Zero rows → the existing email path, unchanged. Update the class comment's step 1 to describe the multi-row rule. In `AuthenticationService.call`, add `rescue UserAuthenticationService::AmbiguousAccount => e` after the `UnverifiedEmailConflict` clause: `Rails.logger.warn "Ambiguous sign-in: #{e.message}"` and the return hash from Interfaces.

- [ ] **Step 5: Run to verify they pass**

Run: `bin/rails test test/lib/services/user_authentication_service_test.rb test/lib/services/authentication_service_test.rb test/controllers/auth_controller_test.rb`
Expected: PASS

- [ ] **Step 6: Commit**

```bash
git add app/lib/services/user_authentication_service.rb app/lib/services/authentication_service.rb test/lib/services/
git commit -m "Select deterministically among accounts sharing a sign-in uid"
```

### Task 2: Cleanup service and rake task

**Files:**
- Create: `app/lib/services/shared_auth_uid_cleanup.rb`
- Modify: `lib/tasks/firebase_migration.rake` (new task in the `firebase` namespace)
- Test: `test/lib/services/shared_auth_uid_cleanup_test.rb`, `test/lib/tasks/firebase_shared_uids_rake_test.rb` (follow `test/lib/tasks/books_goodreads_rake_test.rb`'s load-one-file setup)

**Interfaces:**
- Produces: `Services::SharedAuthUidCleanup.call(apply: false, project_id: Rails.application.config.x.firebase_project_id) -> Result` where `Result = Struct.new(:success?, :data, :errors, keyword_init: true)` and `data` is `{applied: Boolean, same_person_groups: Integer, groups: [{uid_prefix: String, row_ids: [Integer], kept_id: Integer|nil, cleared_ids: [Integer], decision: :fix|:inconclusive, reason: String|nil}]}`.
- Produces: rake task `firebase:clear_foreign_auth_uids` (desc: "Remove a sign-in uid from accounts it does not belong to. Dry run unless APPLY=1.").

Decision per group (person rows sharing a uid with two or more distinct non-blank `LOWER(email)`):
- Any row in the group has a blank email → `:inconclusive`, reason `"blank email"`.
- `FirebaseAccountLookup.call(uid, project_id:)` raises `FirebaseAccountLookup::Error` → `:inconclusive`, reason `"lookup failed"`.
- Provider-record emails (`entry["email"]`, downcased, compacted) matching exactly one row → `:fix`; `kept_id` = that row; every other row is cleared. Zero or several matching → `:inconclusive`, reason `"no owner match"` / `"several owner matches"`.
- Clearing a row (only when `apply`), inside one transaction per group: `sessions.destroy_all`; `update_columns(auth_uid: nil, provider_data: {}, auth_data: nil, updated_at: Time.current)`, plus `external_provider_uid: nil` when it is among the entries' `rawId`s, `display_name: nil` when among their `displayName`s, `photo_url: nil` when among their `photoUrl`s.
- Groups with one distinct email only increment `same_person_groups`.

- [ ] **Step 1: Write the failing service tests** (stub `Services::FirebaseAccountLookup.call`; share a uid between fixture rows with `update_columns`)

```ruby
test "dry run reports a fix and writes nothing" do
  # google_user + password_user share "uid-x"; lookup returns googleuser@example.com
  result = Services::SharedAuthUidCleanup.call(project_id: "p")
  group = result.data[:groups].sole
  assert_equal [:fix, users(:google_user).id, [users(:password_user).id]], [group[:decision], group[:kept_id], group[:cleared_ids]]
  assert_equal "uid-x", users(:password_user).reload.auth_uid
end

test "apply clears the stray row and keeps the owner" do
  # stray row also has a session, external_provider_uid "g-1", display_name "Owner Name";
  # lookup entry: {"email" => "googleuser@example.com", "rawId" => "g-1", "displayName" => "Owner Name"}
  Services::SharedAuthUidCleanup.call(apply: true, project_id: "p")
  stray = users(:password_user).reload
  assert_equal [nil, nil, nil, {}], [stray.auth_uid, stray.external_provider_uid, stray.display_name, stray.provider_data]
  assert_equal 0, stray.sessions.count
  assert_equal "uid-x", users(:google_user).reload.auth_uid
end

test "a lookup that matches no row leaves the group alone" do
  # lookup returns nobody@example.com
  # assert decision :inconclusive, reason "no owner match", both rows still hold "uid-x" after apply: true
end

test "a failed lookup is inconclusive and the run continues" do
  # two groups; lookup raises Services::FirebaseAccountLookup::Error for one uid, matches for the other
  # assert one :inconclusive "lookup failed" and one :fix applied
end

test "a group with a blank-email row is inconclusive" do
  # third row with email nil shares the uid; assert :inconclusive "blank email" and no lookup call
end

test "same-person groups are counted and never touched" do
  # two rows share uid and the same email; assert same_person_groups == 1, groups empty, lookup never called
end

test "a uid shared with a service account is ignored" do
  # one person row + one account_kind: service row share uid: no group at all
end
```

Write each commented test out in full in the same style as the first two.

- [ ] **Step 2: Write the failing rake test:** with `Services::SharedAuthUidCleanup.expects(:call).with(apply: false)` returning a Result with one `:fix` group, invoking the task prints a line containing the uid prefix and the row ids and the word `DRY RUN`; with `ENV["APPLY"] = "1"` (restored in `ensure`) it calls with `apply: true`. Assert no `@` character appears in the output.

- [ ] **Step 3: Run to verify they fail**

Run: `bin/rails test test/lib/services/shared_auth_uid_cleanup_test.rb test/lib/tasks/firebase_shared_uids_rake_test.rb`
Expected: FAIL (uninitialized constant / task not defined)

- [ ] **Step 4: Implement the service and task.** Group query: `User.person.where.not(auth_uid: [nil, ""]).group(:auth_uid).having("count(*) > 1").pluck(:auth_uid)`. A class comment says why the task exists in neutral terms (rows copied in carrying a uid that belongs to another person's account) without names. The rake task prints one line per group (`uid_prefix decision kept=<id> cleared=<ids> reason`), then the same-person count, and aborts on `!result.success?`.

- [ ] **Step 5: Run to verify they pass**

Run: `bin/rails test test/lib/services/shared_auth_uid_cleanup_test.rb test/lib/tasks/firebase_shared_uids_rake_test.rb`
Expected: PASS

- [ ] **Step 6: Commit**

```bash
git add app/lib/services/shared_auth_uid_cleanup.rb lib/tasks/firebase_migration.rake test/lib/services/shared_auth_uid_cleanup_test.rb test/lib/tasks/firebase_shared_uids_rake_test.rb
git commit -m "Add a task that removes a sign-in uid from accounts it does not belong to"
```

### Task 3: Legacy user sync never inserts a shared uid

**Files:**
- Modify: `app/lib/services/books_migration/user_migrator.rb` (override `flush`, add `extra_result_data`, class comment)
- Test: `test/lib/services/books_migration/user_migrator_test.rb`

**Interfaces:**
- Consumes: `BulkUpsertMigrator#flush(rows)` (calls `upsert_all` and counts).
- Produces: result `data[:blanked_auth_uids]` (Integer): rows that were **new** to `users` and inserted with a blank uid.

- [ ] **Step 1: Write the failing tests** (use the file's `run_migrator` / `legacy_attrs` helpers)

```ruby
test "a new legacy row whose uid another account holds is inserted with a blank uid" do
  users(:google_user).update_columns(auth_uid: "fb-held")
  result = run_migrator([legacy_attrs("id" => 90101, "auth_uid" => "fb-held")])
  assert_nil User.find(90101).auth_uid
  assert_equal 1, result[:data][:blanked_auth_uids]
end

test "two new legacy rows sharing a uid in one batch are both inserted blank" do
  result = run_migrator([legacy_attrs("id" => 90102, "auth_uid" => "fb-twin"), legacy_attrs("id" => 90103, "email" => "u90103@example.com", "auth_uid" => "fb-twin")])
  assert_equal [nil, nil], [User.find(90102).auth_uid, User.find(90103).auth_uid]
  assert_equal 2, result[:data][:blanked_auth_uids]
end

test "a new legacy row with an unshared uid keeps it" do
  run_migrator([legacy_attrs("id" => 90104, "auth_uid" => "fb-own")])
  assert_equal "fb-own", User.find(90104).auth_uid
end

test "an existing row that shares a uid is not counted on later runs" do
  users(:google_user).update_columns(auth_uid: "fb-held")
  run_migrator([legacy_attrs("id" => 90105, "auth_uid" => "fb-held")])
  result = run_migrator([legacy_attrs("id" => 90105, "auth_uid" => "fb-held")])
  assert_equal 0, result[:data][:blanked_auth_uids]
end
```

- [ ] **Step 2: Run to verify they fail**

Run: `bin/rails test test/lib/services/books_migration/user_migrator_test.rb`
Expected: the new tests FAIL; existing ones pass.

- [ ] **Step 3: Implement `flush(rows)`** in `UserMigrator`: one query for the batch's ids already in `users`; one for `User.where(auth_uid: batch_uids).pluck(:id, :auth_uid)`. For each row **not already in `users`** whose uid is held by a `users` row with a different id, or appears on another row of the same batch, set `auth_uid: nil` and increment `@blanked_auth_uids` (initialise to 0 in `preload_context`). Then `super`. `extra_result_data` returns `{blanked_auth_uids: @blanked_auth_uids}`. Existing rows are left as they are: `on_duplicate` already never updates `auth_uid`.

- [ ] **Step 4: Run to verify they pass**

Run: `bin/rails test test/lib/services/books_migration/`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add app/lib/services/books_migration/user_migrator.rb test/lib/services/books_migration/user_migrator_test.rb
git commit -m "Legacy user sync inserts a new account without a uid another account holds"
```

### Task 4: Docs and full verification

**Files:**
- Modify: the feature doc that covers sign-in (find it via `docs/manifest.yml`, `shared` entries, auth/Firebase): add the multi-row rule, the `:ambiguous_account` code, and the cleanup task with its dry-run/APPLY usage. Neutral wording, no accounts named. Update its manifest summary if it no longer matches.
- Modify: `docs/books-launch-todo` file only if `docs/manifest.yml` shows one exists for cutover steps: add "after deploy, run `bin/rails firebase:clear_foreign_auth_uids`, review, then `APPLY=1`".

- [ ] **Step 1: Update docs** as above.
- [ ] **Step 2: Run the full suite and lint**

Run: `bin/rails test && bundle exec standardrb`
Expected: 0 failures, 0 errors, no new warning lines; standardrb clean.

- [ ] **Step 3: Commit**

```bash
git add docs/
git commit -m "Document account selection at sign-in and the uid cleanup task"
```

No E2E test: no new page or flow; the refusal is an existing error path.
