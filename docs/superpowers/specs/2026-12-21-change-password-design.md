# Change password (books)

## Why

On launch day (2026-12-21) a member asked by email how to change their password. There is no way to do
it while signed in: the only route is Logout, Login, enter email, Continue, "Forgot password?". About 31%
of people who signed in over the last 30 days (197 of 642, measured 2026-12-21) use a password, and
old-site members are arriving with passwords that are years old.

## Goals

- A signed-in reader who uses a password can change it on the site in under a minute.
- A reader who has forgotten the current password can get a reset email from the same page.
- A reader who signs in with Google, Apple, Facebook or X is told there is no password to change.

## Not included

- Music and games. Books only for now.
- Signing out other devices after a change. The existing reset email does not do it either; follow-up.
- Changing an email address, or adding a password to a social-login account.

## Must not happen

- A password reaches Rails, a log, or the page URL.
- Changing the password signs the reader out of the site or creates a second session.

## Approaches

- **A. Form on the site (chosen by Shane).** Current and new password, checked and set by Firebase in the
  browser. Finishes on the page. Costs a page, a small script and a browser test.
- **B. Only an "Email me a reset link" button.** Smallest change, but the reader leaves the site and the
  email can land in junk. Kept as the fallback link inside A.
- **Rejected: Rails sets the password through the Firebase admin API.** Passwords would pass through our
  server for no gain.

## Design

**Menu.** "Change password" in `books/shared/_account_menu`, directly above Logout. Shown to every
signed-in reader, because that markup is in edge-cached HTML and must be the same for everyone.

**Page.** `GET /my/password`, books host, `Books::My::PasswordsController#show`. Requires sign-in and is
never cached, like `Books::My::ProfilesController`. There is no write route. It uses `PageComponent`
(`:narrow`), `PageHeaderComponent` and `PanelComponent`.

    Change password
      Current password   [            ]
      New password       [            ]   At least 6 characters.
      [ Change password ]
      Forgot your current password? Email me a reset link

- `external_provider` names a social provider: no form. "You sign in with Google, so there's no password
  to change here." The label comes from `config/auth_providers.json`.
- Anything else, including the few accounts with no provider recorded: the form.
- `external_provider` is the method last used, so someone who has both sees the one they used last.

**In the browser.** A new Stimulus controller loads Firebase only when a form is submitted or the reset
link is clicked, through the existing `services/firebase_loader`. A new `EmailProvider#changePassword`
calls `signInWithEmailAndPassword` with the account's email and the current password, then
`updatePassword`.

- It signs in to Firebase again instead of relying on Firebase's remembered user, because Firebase and
  the Rails session forget people independently. This also meets Firebase's recent-sign-in requirement.
- It must not call the existing `signIn`, which posts to `/auth/sign_in` and replaces the Rails session.
- The reset link calls the existing `sendPasswordReset` with the account's email.

**Messages**, shown on the page:

| Case | Message |
|---|---|
| Changed | "Your password has been changed." Both fields are cleared. |
| Wrong current password | "Your current password is incorrect." |
| New password refused as too weak | The existing "Password must be at least 6 characters." |
| Too many attempts | The existing "Too many failed attempts. Please try again later." |
| Reset link sent | "We sent a reset link to <email>. Check your junk folder if it doesn't arrive." |
| Anything else | "Something went wrong. Please try again." |

The button is disabled while a request is running. Fields use `autocomplete="current-password"` and
`"new-password"` so password managers save the change. There is one new-password field with a Show
toggle, not a second "confirm" field.

**Tests.** Controller tests: signed out, password account, social account, no provider recorded, and
no-cache headers. A Playwright test with Firebase's responses stubbed covers success, wrong current
password, the reset link, and that no request goes to `/auth/sign_in`. One manual check with a real
account before merging, because the stub cannot prove Firebase accepts the change.

**Docs.** Update `docs/features/authentication.md`, and its `docs/manifest.yml` entry if the summary changes.

## Left to the builder

Names of Stimulus targets, exact markup and how the Firebase stubs are built.
