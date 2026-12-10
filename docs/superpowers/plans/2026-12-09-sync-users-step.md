# Legacy sync users step Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The users step inserts legacy users that are new here and, on rows that already exist here, keeps sign-in identity and role, fills only the blanks the design allows, and refreshes profile fields only when legacy is newer.

**Architecture:** `UserMigrator` keeps its bulk `upsert_all`, but passes a hand-written `on_duplicate` SQL fragment so each column's rule runs inside Postgres' `ON CONFLICT (id) DO UPDATE`. `BulkUpsertMigrator` gains an `on_duplicate` hook (default `:update`, Rails' default). `UserDataDiff` gains a count of the blank `auth_uid` values the step would fill, and `SyncReport` prints it.

**Tech Stack:** Rails 8.1.4, PostgreSQL, Minitest 6 + Mocha + fixtures.

**Spec:** `docs/superpowers/specs/2026-12-09-sync-users-step-design.md`

**Revised 2026-12-10:** the `auth_uid` fill (Task 1) and the report's fill count (Task 2) were dropped after review. A blank `auth_uid` is never filled. The spec has the current rules.

## Global Constraints

- All Rails commands from `web-app/`. Lint is `bundle exec standardrb`, never `bin/rubocop`. No brakeman.
- The repository is public. Code comments, test names, commit messages and docs describe the change in neutral words: "accounts are maintained here", "legacy is no longer the authority for sign-in identity and role". Never describe how a legacy row could come to hold someone else's identity, never use the word "takeover", never mention the legacy app's sign-in code.
- Minitest 6: `assert_equal nil, x` is a hard failure; use `assert_nil` or compare tuples.
- "Blank" means NULL or only whitespace, on both sides: `NULLIF(BTRIM(col), '') IS NULL`.
- Never-updated columns on an existing row: `role`, `email`, `email_verified`, `external_provider_uid`, `auth_data`, `provider_data`, `external_provider`, `created_at`.
- Profile columns (legacy wins only when `EXCLUDED.updated_at > users.updated_at`, strictly): `name`, `display_name`, `photo_url`, `sign_in_count`, `last_sign_in_at`, `legacy_v1_data`, `legacy_migrated`.
- New rows: every column from legacy except `role`, which is always `User.roles[:user]` (0).

## Review Focus

1. A legacy or local value that is an empty string or spaces, not NULL: treated as blank for `auth_uid`, `email` and `stripe_customer_id`. Test in Task 1 ("whitespace counts as blank").
2. Fill conditions all hold but legacy's own `auth_uid` is blank: the row here must stay NULL, never become `''`. Test in Task 1.
3. Equal `updated_at` on both sides: the row here keeps its profile values (strict `>`). Test in Task 1.
4. One batch mixing a new id and an existing id: the new row is inserted with role `user` and the existing row follows the update rules. Test in Task 1.
5. A legacy row at or above 150,000 inside a run that also has valid rows: the run fails naming the id, and the account here with that id is unchanged. Test in Task 1.

---

### Task 1: The users step keeps accounts maintained here

**Files:**
- Modify: `web-app/app/lib/services/books_migration/bulk_upsert_migrator.rb` (`flush`, new `on_duplicate` hook)
- Modify: `web-app/app/lib/services/books_migration/user_migrator.rb` (`build_rows`, new `on_duplicate`, class comment)
- Test: `web-app/test/lib/services/books_migration/user_migrator_test.rb`

**Interfaces:**
- Produces: `BulkUpsertMigrator#on_duplicate` (private; returns `:update` by default, or an `Arel.sql` fragment), passed as `target_model.upsert_all(rows, unique_by:, on_duplicate:, record_timestamps:)`.

- [ ] **Step 1: Write the failing tests**

Reuse `run_migrator` and `legacy_attrs` unchanged; the tests below override per case. Use `updated_at` values to control "newer": the default legacy `updated_at` is `Time.utc(2016, 1, 1)`, so a second run with `"updated_at" => Time.utc(2017, 1, 1)` is "legacy newer".

```ruby
test "a second run keeps the sign-in fields of a user who already exists" do
  run_migrator([legacy_attrs])
  run_migrator([legacy_attrs("auth_uid" => "other-uid", "email" => "other@example.com",
    "email_verified" => false, "external_provider_uid" => "999", "auth_data" => {"uid" => "other-uid"},
    "provider_data" => "{\"1\":{\"providerId\":\"twitter.com\"}}", "external_provider" => 1,
    "updated_at" => Time.utc(2017, 1, 1))])
  u = User.find(90001)
  assert_equal ["fb-9", "u90001@example.com", true, "100005840193753", {"uid" => "fb-9"},
    {"2" => {"providerId" => "google.com"}}, "google"],
    [u.auth_uid, u.email, u.email_verified, u.external_provider_uid, u.auth_data, u.provider_data, u.external_provider]
end

test "a second run does not make an existing row findable by legacy's new uid" do
  run_migrator([legacy_attrs])
  run_migrator([legacy_attrs("auth_uid" => "other-uid", "role" => 1, "updated_at" => Time.utc(2017, 1, 1))])
  assert_nil User.person.find_by(auth_uid: "other-uid")
end

test "a second run keeps the role of a user who already exists" do
  run_migrator([legacy_attrs])
  run_migrator([legacy_attrs("role" => 1, "updated_at" => Time.utc(2017, 1, 1))])
  assert_equal "user", User.find(90001).role
end

test "a role change made here survives the next run" do
  run_migrator([legacy_attrs])
  User.find(90001).update_columns(role: User.roles[:editor])
  run_migrator([legacy_attrs("updated_at" => Time.utc(2017, 1, 1))])
  assert_equal "editor", User.find(90001).role
end

test "a new legacy user is inserted with the user role" do
  run_migrator([legacy_attrs("id" => 90020, "role" => 1)])
  assert_equal "user", User.find(90020).role
end

test "a legacy row at or above the reserved id fails the run and leaves the account here alone" do
  native = User.create!(id: 150_123, email: "here@example.com", auth_uid: "here-uid", role: :admin)
  result = run_migrator([legacy_attrs("id" => 90021), legacy_attrs("id" => 150_123, "email" => "legacy@example.com", "auth_uid" => "legacy-uid")])
  assert_not result[:success]
  assert_match "150123", result[:error]
  native.reload
  assert_equal ["here@example.com", "here-uid", "admin"], [native.email, native.auth_uid, native.role]
end

test "a legacy row below the ceiling leaves an account created here alone" do
  native = User.create!(id: 150_124, email: "here2@example.com", auth_uid: "here-uid-2", role: :admin)
  result = run_migrator([legacy_attrs("id" => 90022, "email" => "legacy2@example.com", "auth_uid" => "legacy-uid-2")])
  assert result[:success], result[:error]
  native.reload
  assert_equal ["here2@example.com", "here-uid-2", "admin"], [native.email, native.auth_uid, native.role]
end

test "a V1 uid written here survives the next run" do
  run_migrator([legacy_attrs("auth_uid" => nil)])
  User.find(90001).update_columns(auth_uid: "tgbv1-90001")
  run_migrator([legacy_attrs("auth_uid" => nil, "updated_at" => Time.utc(2017, 1, 1))])
  assert_equal "tgbv1-90001", User.find(90001).auth_uid
end
```

The `auth_uid` fill. Base case: first run with `"email" => nil, "auth_uid" => nil`; second run with `"email" => nil, "auth_uid" => "late-uid"`.

```ruby
test "fills a blank uid when neither side has an email and the role is user" do
  # first run: email nil, auth_uid nil; second: email nil, auth_uid "late-uid"
  assert_equal "late-uid", User.find(90001).auth_uid
end
test "does not fill a blank uid when the row here has an email"          # first run email present, auth_uid nil; second email present -> nil
test "does not fill a blank uid when the legacy row has an email"        # here email nil (update_columns after first run is fine, or first run nil); second run email "x@example.com" -> nil
test "does not fill a blank uid when the role here is not user"          # update_columns(role: editor) between runs -> nil
test "never replaces a uid that is already set here"                     # first run auth_uid "first-uid", email nil; second "late-uid" -> "first-uid"
test "a blank legacy uid leaves the row here nil"                        # fill conditions hold, second run auth_uid "  " -> assert_nil
test "whitespace counts as blank"                                        # here email "  " and auth_uid "" (update_columns), legacy email " " -> filled with "late-uid"
```

`stripe_customer_id`:

```ruby
test "fills a blank stripe customer id"            # first nil, second "cus_1" -> "cus_1"
test "never replaces a stripe customer id"         # first "cus_1", second "cus_2" -> "cus_1"
```

Profile columns (`name`, `display_name`, `photo_url`, `sign_in_count`, `last_sign_in_at`, `legacy_v1_data`, `legacy_migrated`), each test asserting all seven as one tuple:

```ruby
test "takes profile fields from legacy when legacy is newer"     # second run changes all seven, updated_at 2017 -> legacy's seven; updated_at == 2017
test "keeps profile fields when the row here is newer"           # after first run, update_columns(display_name: "Here", updated_at: Time.utc(2018,1,1)); second run 2017 -> "Here", updated_at stays 2018
test "keeps profile fields when both sides have the same updated_at" # second run changes values, same 2016 updated_at -> first run's values
```

And one batch with a new and an existing id:

```ruby
test "one run inserts a new user and updates an existing one by their own rules"
# seed 90001; run [legacy_attrs("role" => 1, "updated_at" => 2017, "display_name" => "New"), legacy_attrs("id" => 90030, "role" => 2)]
# -> 90001 role "user", display_name "New"; 90030 exists with role "user"
```

Existing tests in this file stay; none pins the overwrite. In "takes profile fields from legacy when legacy is newer", the second run also passes a different `created_at`; assert `created_at` is still `Time.utc(2015, 4, 28, 5, 28, 51)`.

- [ ] **Step 2: Run the tests and confirm the new ones fail**

Run: `bin/rails test test/lib/services/books_migration/user_migrator_test.rb`
Expected: the sign-in-fields, findable, role, role-change, inserted-role, ceiling, V1, "does not fill" (email here / legacy email / role / already set), stripe-replace, "row here is newer" and "same updated_at" tests FAIL; the controls and fill-positive tests may pass.

- [ ] **Step 3: Add the `on_duplicate` hook to `BulkUpsertMigrator`**

`flush` passes `on_duplicate: on_duplicate`; private `def on_duplicate = :update`. Other subclasses are unchanged in behaviour.

- [ ] **Step 4: Implement the rules in `UserMigrator`**

`build_rows`: call `Services::BooksMigration.raise_if_at_ceiling!("users", attrs["id"])` first; set `role: User.roles[:user]`. Override private `on_duplicate` returning `Arel.sql(...)` built from these expressions (table name `users`, `blank(x)` meaning `NULLIF(BTRIM(x), '') IS NULL`):

```sql
auth_uid = CASE
  WHEN blank(users.auth_uid) AND blank(users.email) AND blank(EXCLUDED.email)
   AND users.role = <User.roles[:user]>
  THEN COALESCE(NULLIF(BTRIM(EXCLUDED.auth_uid), ''), users.auth_uid)
  ELSE users.auth_uid END,
stripe_customer_id = CASE WHEN blank(users.stripe_customer_id)
  THEN NULLIF(BTRIM(EXCLUDED.stripe_customer_id), '') ELSE users.stripe_customer_id END,
<each profile column> = CASE WHEN EXCLUDED.updated_at > users.updated_at
  THEN EXCLUDED.<col> ELSE users.<col> END,
updated_at = GREATEST(users.updated_at, EXCLUDED.updated_at)
```

Build the profile assignments from a `PROFILE_COLUMNS` constant. Rewrite the class comment: legacy users new here are inserted with role `user`; on an existing row the sign-in identity and role are maintained here, a blank `auth_uid` is filled only for accounts with no email on either side (sign-in cannot link those by email), a blank `stripe_customer_id` is filled (a legacy subscriber's membership attaches through it), and profile fields follow whichever side changed last. Keep the existing notes on callbacks, validations and timestamps.

- [ ] **Step 5: Run the file's tests**

Run: `bin/rails test test/lib/services/books_migration/user_migrator_test.rb test/lib/services/books_migration/firebase_uid_backfill_test.rb test/lib/services/books_migration/sync_test.rb`
Expected: all PASS.

- [ ] **Step 6: Lint and commit**

```bash
bundle exec standardrb app/lib/services/books_migration/ test/lib/services/books_migration/user_migrator_test.rb
git add app/lib/services/books_migration/bulk_upsert_migrator.rb app/lib/services/books_migration/user_migrator.rb test/lib/services/books_migration/user_migrator_test.rb
git commit -m "Legacy sync: the users step keeps sign-in identity and role on existing accounts"
```

---

### Task 2: The sync report says what the users step now does

**Files:**
- Modify: `web-app/app/lib/services/books_migration/legacy_source.rb`
- Modify: `web-app/test/support/books_legacy_sync_helper.rb` (`FakeLegacySource`)
- Modify: `web-app/app/lib/services/books_migration/user_data_diff.rb` (`users`)
- Modify: `web-app/app/lib/services/books_migration/sync_report.rb` (users line note)
- Test: `web-app/test/lib/services/books_migration/user_data_diff_test.rb`, `web-app/test/lib/services/books_migration/sync_report_test.rb`

**Interfaces:**
- Produces: `LegacySource#email_less_uid_user_ids -> Array<Integer>`: legacy user ids whose `auth_uid` is not blank and whose `email` is blank (same blank definition as Task 1). `FakeLegacySource.new(email_less_uid_user_ids: [])` answers the same.
- Produces: `UserDataDiff#call[:users][:uid_fills] -> Integer`: of those ids, rows here with blank `auth_uid`, blank `email` and role `user`.

- [ ] **Step 1: Write the failing tests**

In `user_data_diff_test.rb`:

```ruby
test "counts the blank uids the users step would fill"
# rows here: id A blank uid/email role user; id B blank uid, email present; id C blank uid/email, role editor;
# id D uid set, no email. Fake legacy email_less_uid_user_ids: [A, B, C, D, 9_999_999 (not here)]
# -> user_data_diff(legacy)[:users][:uid_fills] == 1
```

Update the existing "counts users to insert and update, and those legacy deleted" expectation to include `uid_fills: 0`.

In `sync_report_test.rb`, add `uid_fills: 3` to `user_data[:users]` and:

```ruby
test "the users line says identity and role are kept here and counts uid fills"
# out includes "sign-in identity and role kept here" and "3 blank sign-in ids filled (no email on either side)"
# and still includes "2 deleted on legacy (counted, not applied)"
```

- [ ] **Step 2: Run them and confirm they fail**

Run: `bin/rails test test/lib/services/books_migration/user_data_diff_test.rb test/lib/services/books_migration/sync_report_test.rb`
Expected: FAIL (unknown keyword / missing key / missing text).

- [ ] **Step 3: Implement**

`LegacySource#email_less_uid_user_ids` as a `LegacyBooks::User.where(...)` pluck of `:id`. `UserDataDiff#users` merges `uid_fills:`. `SyncReport#user_data_lines` users note becomes: `"update = profile fields only; sign-in identity and role kept here; #{n} blank sign-in ids filled (no email on either side); #{d} deleted on legacy (counted, not applied)"`. Fix the comment on `UserDataDiff#users` if it no longer describes the step.

- [ ] **Step 4: Run the tests**

Run: same command as Step 2. Expected: PASS.

- [ ] **Step 5: Lint and commit**

```bash
bundle exec standardrb app/lib/services/books_migration/ test/
git add -A app/lib/services/books_migration test/support/books_legacy_sync_helper.rb test/lib/services/books_migration
git commit -m "Sync report: the users line says what the users step now updates"
```

---

### Task 3: Sign-in lands on one account across providers

Characterization tests only; no app code changes. If any fails, stop and report: the design says sign-in is unchanged.

**Files:**
- Test: `web-app/test/lib/services/authentication_service_test.rb`

- [ ] **Step 1: Write the tests**

One test that loops over every ordered pair of `%w[google.com apple.com facebook.com]` (six pairs), using the file's `FirebaseTokenHelper.token` and `call`. For each pair `i`: sign in with provider A (`"sub" => "pair-#{i}-a"`, `"email" => "pair#{i}@example.com"`), then provider B (`"sub" => "pair-#{i}-b"`, same email). Assert both results succeed, `result_b[:user].id == result_a[:user].id`, the row's `auth_uid` is now `"pair-#{i}-b"`, and `User.where("LOWER(email) = ?", "pair#{i}@example.com").count == 1`. Guard against a vacuous loop with an assertion on the pair count (6). Name: `"a reader moving between Google, Apple and Facebook with the same email keeps one account"`.

A second test for a legacy-origin row: create `User.create!(id: 90_040, email: "legacy-reader@example.com", auth_uid: nil)` (role user), sign in with `apple.com` and that email, assert the same id comes back.

- [ ] **Step 2: Run them**

Run: `bin/rails test test/lib/services/authentication_service_test.rb`
Expected: PASS.

- [ ] **Step 3: Commit**

```bash
git add test/lib/services/authentication_service_test.rb
git commit -m "Tests: one account across Google, Apple and Facebook sign-ins with the same email"
```

---

### Task 4: Docs describe the new users step

**Files:**
- Modify: `docs/features/books-legacy-sync.md` (line 13's summary "users ... matched to legacy"; line 40 "user-data steps converge on legacy"; the table row "Users | Overwritten by id ..." near line 69; the report paragraph near line 98)
- Modify: `docs/launch-todo.md` section 3.1 (`firebase:backfill_v1_uids` bullet) and section 5.1 step 5 (drop "After the final sync, because the sync's user overwrite resets `users.auth_uid`"; keep "Import before backfill")
- Modify (comment only): `web-app/app/lib/services/books_migration/firebase_uid_backfill.rb` header, only if it says the sync resets `auth_uid` (the `data_migration:all` truncate note stays)

- [ ] **Step 1: Edit**

The Users row: new legacy users are inserted with role `user` (staff roles are granted here); on existing rows the sign-in identity (`auth_uid`, `email`, `email_verified`, `external_provider_uid`, `auth_data`, `provider_data`, `external_provider`) and `role` are maintained here; a blank `auth_uid` is filled from legacy only when neither side has an email and the role is `user`; a blank `stripe_customer_id` is filled, never replaced; profile fields follow whichever side changed last; legacy ids at or above 150,000 stop the run; deletions are counted, never applied. The report paragraph: users `update` counts rows whose profile fields legacy changed last, and the line counts blank sign-in ids filled. Neutral wording per Global Constraints. Run the `avoid-ai-writing` skill's detect mode over the changed paragraphs if available.

- [ ] **Step 2: Commit**

```bash
git add docs/features/books-legacy-sync.md docs/launch-todo.md web-app/app/lib/services/books_migration/firebase_uid_backfill.rb
git commit -m "Docs: the legacy sync's users step keeps accounts maintained here"
```

---

### Task 5: Verify the branch

- [ ] **Step 1:** `bin/rails test` — expected: 0 failures, 0 errors, no new warning lines.
- [ ] **Step 2:** `bundle exec standardrb` — expected: no offenses.
- [ ] **Step 3:** `bin/rails data_migration:sync_report` against development (read-only; needs the legacy dev DB). Expected: runs, and the users line shows the new note and a `uid_fills` number. If the legacy DB is missing, say so rather than skipping silently.
- [ ] **Step 4:** Run `/security-review` on the branch and address findings.
- [ ] **Step 5:** Ask Shane before pushing or opening the PR. PR title: `Legacy sync: the users step no longer rewrites existing accounts`. Body per the brief's public wording.
