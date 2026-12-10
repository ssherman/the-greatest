# Legacy sync: the users step keeps accounts maintained here

## Why

`Services::BooksMigration::UserMigrator` upserts every legacy user by id on every run of
`data_migration:sync`, and legacy's value wins for every column. That was right for the first
migration. It is wrong once accounts are maintained here: the sync resets the `tgbv1-` uids the V1
backfill writes, puts back the role of any legacy-origin account whose role was changed here, and
rewinds what a sign-in here wrote (display name, photo, sign-in count). Legacy should stop being the
authority for an existing account's sign-in identity and role.

Separately, the users step is the one migrator without the reserved-id guard
(`Services::BooksMigration.raise_if_at_ceiling!`).

## Goals

- Legacy users that do not exist here are still inserted, every run.
- On a row that already exists here, the sync never changes `auth_uid`, `email`, `email_verified`,
  `external_provider_uid`, `role`, `auth_data`, `provider_data` or `external_provider`. A blank
  `auth_uid` here stays blank.
- Beta testers with accounts on both sites keep what they did here.
- The users step refuses a legacy id at or above `RESERVED_CEILINGS["users"]`.

## Non-goals

- Changing sign-in. A reader who moves between Google, Apple and Facebook still lands on one account
  when the provider supplies the same email (`user_authentication_service.rb`). Tests per provider
  pair confirm this; no code there changes.
- A claiming flow for email-less accounts.
- Deleting users that legacy deleted (still counted only).

## The rules, per column, on a row that already exists here

| Column | Rule |
|---|---|
| `auth_uid`, `role`, `email`, `email_verified`, `external_provider_uid`, `auth_data`, `provider_data`, `external_provider`, `created_at` | Never updated, a blank `auth_uid` included. |
| `stripe_customer_id` | Filled from legacy only when blank here; never replaced. A legacy subscriber's membership attaches through `users.stripe_customer_id` (`ReconcileCustomer#resolve_user`), so a reader who subscribes on legacy after the first sync still needs it brought over. |
| `name`, `display_name`, `photo_url`, `sign_in_count`, `last_sign_in_at`, `legacy_v1_data`, `legacy_migrated` | Taken from legacy only when the legacy row's `updated_at` is newer than the row here. Whichever side changed last wins. |
| `updated_at` | The later of the two. |

"Blank" means NULL or only whitespace, on both sides.

Why a blank `auth_uid` is not filled either: an earlier version of this design filled it for
accounts with no email on either side, since sign-in here cannot link those by email. It was dropped
during review (2026-12-10, Shane's call): legacy's record of an email-less account's identity is not
reliable enough to decide who owns the account here, and the fill would have made the first value
permanent. The cost is small. In the dev data every legacy uid on an email-less account was already
here, and only 3 email-less legacy users signed in during the past year. An email-less reader who
first signs in on legacy after their row was copied gets a new account here; a later claim step that
checks the provider id inside the verified sign-in token can reconnect them. Accounts with an email
need nothing from legacy: the owner's next sign-in here links by email.

New rows (id not here yet) are inserted with every column from legacy, except `role`, which is
always `user`. Staff roles are granted here by hand.

The rules apply to every caller of `UserMigrator`: the sync (weekly and `FINAL=1`),
`data_migration:users` and `data_migration:all`. No flag.

## Approaches

- **A. One `upsert_all` per batch with a hand-written `ON CONFLICT ... DO UPDATE` (chosen).** Each
  column's rule is a SQL expression over `users.*` and `EXCLUDED.*`. Each row is decided and written
  in one statement, so a sign-in landing on the same row mid-sync cannot be overwritten: the
  statement sees the identity the sign-in wrote. Cost: the rules live in SQL, so tests pin each one.
- B. Insert new users, then a Ruby pass that reads existing rows and updates them. Rules read more
  easily, but a sign-in between the read and the write is lost unless each update repeats the
  checks in its `WHERE`, which brings A's SQL back. One extra read per batch of ~150,000 rows.
- C. Insert-only. Simplest, but drops the profile refresh and the `stripe_customer_id` fill.

Shane picked A.

## Other changes

- **Ceiling guard:** `build_rows` calls `raise_if_at_ceiling!("users", attrs["id"])`. The base class
  turns the raise into a failed result naming the id, and the sync stops on it.
- **Sync report:** the users line's `update` is now exactly the rows whose profile fields the step
  refreshes (legacy newer), and its note says identity and role are kept here.
- **`firebase:backfill_v1_uids`:** no code change. The sync no longer resets its uids, so it runs once,
  after the V1 Firebase import, and no longer has to follow the final sync.
- **Docs:** `docs/features/books-legacy-sync.md` (users step and report) and `docs/launch-todo.md`
  sections 3.1 and 5.1 step 5 describe the new behaviour.

## Tests

In `web-app/test/lib/services/books_migration/user_migrator_test.rb`, reusing `run_migrator` and
`legacy_attrs`:

- a second run keeps the sign-in fields of a user who already exists
- a second run keeps the role of a user who already exists
- a role change made here survives the next run
- a second run does not make an existing row findable by legacy's new uid
- a legacy row at or above the reserved id fails the run and leaves the account here alone
- a legacy row below the ceiling leaves an account created here alone (control)
- a new legacy user is inserted with the user role
- `auth_uid`: a blank one is never filled, even on an account with no email; a set one is never
  replaced
- `stripe_customer_id`: fills a blank; never replaces
- profile columns: taken when legacy is newer; kept when the row here is newer
- the identity-describing columns are never updated
- a V1 `tgbv1-` uid survives a run

Existing tests that pin the overwrite change with it. Sign-in: one test per provider pair among
Google, Apple and Facebook, showing a second provider with the same verified email lands on the same
account (added only where `user_authentication_service_test.rb` lacks the pair).

## Left to the builder

Exact SQL shape and the report's wording.
