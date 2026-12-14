# Deterministic account selection at sign-in

Date: 2026-12-13 · Size: small change · Status: approved approach (1), design awaiting review

## Intent

`Services::UserAuthenticationService#find_user` resolves a signed-in Firebase identity to a `users`
row with `User.person.find_by(auth_uid: uid)`. `users.auth_uid` has no unique constraint, and some
rows share a value (from a past signup race and rows copied in by the legacy user sync).
When more than one row matches, `find_by` returns whichever row Postgres yields first. That choice
is arbitrary and can change between query plans, and when the rows belong to different people the
sign-in lands in someone else's account.

The goal is that sign-in never chooses between several rows by accident: it picks the right one
by a stated rule, or it refuses.

## Goals

- A uid that matches exactly one row behaves exactly as today.
- A uid that matches several rows resolves by a deterministic, documented rule.
- When no rule identifies the account, sign-in refuses with a recoverable error rather than guessing.
- Existing rows whose uid belongs to a different person's Firebase account are corrected once.
- The legacy user sync never inserts a new row carrying a uid another row already holds.

## Non-goals

- A unique index on `users.auth_uid`. It needs the same-person duplicate rows merged first and the
  generators fixed; that is its own project.
- Merging same-person duplicate accounts.
- Any change to the legacy (old-site) application.

## Anti-goals

- Moving a returning user out of the account they have been using. Same-person duplicates must keep
  landing where they land today wherever that is knowable.
- Letting an untrusted or unverified address decide between accounts. The tie-break uses only the
  address the service already treats as trusted (`email_trusted?` and the resolver's
  provider-record email), never a client-supplied value.

## Approaches considered

1. **Tie-break plus refuse, plus a one-off cleanup (chosen).** Fixes the selection rule in code and
   corrects today's data, without needing the duplicate merges a constraint would.
2. **Unique index on `auth_uid`.** The real guarantee, but blocked: today's duplicates would fail
   it, and the legacy sync would then abort on every run. Deferred.
3. **Data cleanup only.** Fixes today's rows but leaves the arbitrary pick for any duplicate that
   exists or arises later.

## Design

### Sign-in (`UserAuthenticationService#find_user`)

1. Load every `User.person` row with `auth_uid: uid`, ordered by id.
2. Exactly one: use it (unchanged behaviour; the email resolver is still not called).
3. Several: resolve the email (the existing memoised `email`, which comes from the provider record
   or a verified claim). If it is present **and** `email_trusted?`, keep the rows whose
   `LOWER(email)` equals it.
   - One left: use it.
   - Several left (same-person duplicates): use the most recently signed-in
     (`last_sign_in_at DESC NULLS LAST, id ASC`), so people stay where they have been.
   - None left, or no trusted email: raise a new `AmbiguousAccount` error. `AuthenticationService`
     maps it to a failed sign-in with a "contact us" message and error code `:ambiguous_account`,
     and logs the uid (not the email) at warn level.
4. No uid match: the email path is unchanged.

The error must be rescued above the catch-all in `AuthenticationService.call`, like
`UnverifiedEmailConflict`.

### One-off cleanup (rake task, dry run by default)

For each uid held by more than one `person` row whose emails differ:

- Look up the Firebase account with `Services::FirebaseAccountLookup` and take its provider-record
  emails.
- Rows whose email is among them keep the uid. Rows whose email is not lose `auth_uid` and
  `external_provider_uid`, and any `provider_data` / `auth_data` / `display_name` / `photo_url`
  that came from that identity; their sessions are destroyed.
- When the lookup is inconclusive (no account, no provider email, or no row or several rows
  matching), the group is reported and left alone for a person to decide.
- The dry run prints one line per group: uid prefix, row ids, the decision. `APPLY=1` writes.
  Emails are never printed to logs.

Same-person groups (one distinct email) are reported as a count only and not touched.

### Legacy user sync (`BooksMigration::UserMigrator`)

When building rows for insert, a legacy row whose id has no `users` row yet and whose `auth_uid`
is already held by a different `users` row is inserted with `auth_uid` blank (and is counted in
the result so the run reports it). Existing rows are already left alone by the upsert.

## Testing

- Service tests for each branch of step 3, including a same-person pair choosing the most recently
  signed-in row and an untrusted-email multi-match refusing.
- `AuthenticationService` maps the new error to `:ambiguous_account`.
- Cleanup task: a different-person pair corrected, a same-person pair untouched, an inconclusive
  lookup left alone, dry run writes nothing. Identity Toolkit stubbed.
- Migrator: an insert with a held uid lands blank.

## Rollout

Merge and deploy, then dry-run the cleanup in production, review it, then run it with `APPLY=1`.
PR text describes the change as deterministic account selection. It does not describe affected
accounts.

## Left to the builder

The rake task's name and namespace; exact log wording; how the migrator counts blanked uids.
