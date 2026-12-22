# Change Password Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let a signed-in books reader change their password at `/my/password`.

**Architecture:** Rails serves one private, uncached GET page that decides between a form and a "you sign in with Google" message. The change happens in the browser: a Stimulus controller loads the existing `firebase-auth` bundle on demand and calls a new `EmailProvider#changePassword`. Rails never receives a password.

**Tech Stack:** Rails 8, ViewComponent, Stimulus, Firebase JS SDK 13, DaisyUI 5, Minitest, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-21-change-password-design.md`

## Global Constraints

- Run Rails and yarn commands from `web-app/`.
- Books host only. The only new route is `GET /my/password`.
- A password never reaches Rails, a log or a URL. Password inputs have **no `name` attribute**, so a submit before the JavaScript connects cannot put them in the address bar.
- Never call `EmailProvider#signIn` or anything that posts to `/auth/sign_in`.
- Never import Firebase or a Firebase service from the new controller; use `loadFirebase` from `services/firebase_loader` (`firebase_bundle_isolation_test.rb` guards this).
- The account menu is in edge-cached HTML: the new item is unconditional.
- Use `PageComponent`, `PageHeaderComponent`, `PanelComponent`. No `container`, no DaisyUI v4 classes.
- Controller tests assert behavior, not copy or HTML.

## Review Focus

- The form is submitted before the JavaScript is ready: no password appears in the URL. (Task 2)
- The network or the Firebase bundle fails: a message shows and the button works again. (Task 2)
- The Firebase address differs from `users.email`: the Firebase address is used. (Task 1)
- The password has leading or trailing spaces: it is sent exactly as typed. (Task 2)
- The current password is right but the new one is refused: the message is about the new password. (Task 2)

---

### Task 1: The page and the menu item

**Files:**
- Create (generator): `app/controllers/books/my/passwords_controller.rb`, `app/views/books/my/passwords/show.html.erb`, `test/controllers/books/my/passwords_controller_test.rb`
- Modify: `config/routes.rb` (beside `my/profile`), `app/views/books/shared/_account_menu.html.erb`, `test/integration/books/ad_eligibility_test.rb`, `e2e/tests/books/account/account-menu.spec.ts`

**Interfaces:**
- Produces: `books_my_password_path` → `/my/password`; `@social_provider_label` (String or nil); `@account_email` (String). The form is rendered only when `@social_provider_label` is nil.

- [ ] **Step 1: Generate**

`bin/rails generate controller Books::My::Passwords show --skip-routes`, then delete the generated helper if one appears.

- [ ] **Step 2: Write the failing tests**

All requests send `headers: {"HOST" => Rails.application.config.domains[:books]}`.

```ruby
test "signed out is redirected" # assert_redirected_to "/"

test "a password account gets the form and the page is no-store" do
  # sign_in_as users(:password_user), stub_auth: true
  assert_response :success
  assert_includes response.headers.fetch("Cache-Control"), "no-store"
  assert_nil assigned("social_provider_label")
  assert_equal "passworduser@example.com", assigned("account_email")
end

test "a social account gets its provider's label" # users(:google_user) => "Google"

test "an account with no recorded provider gets the form" # users(:regular_user) => nil label

test "the address Firebase knows wins over the users row" do
  # users(:password_user).update!(provider_data: {"password" => {"email" => "firebase@example.com"}})
  assert_equal "firebase@example.com", assigned("account_email")
end

test "password inputs carry no name, so a plain submit cannot leak them" do
  assert_select "input[type=password]", 2
  assert_select "input[type=password][name]", 0
end

test "is not served on another site" # GET "/my/password" on domains[:music] => 404
```

`assigned(key)` is a private helper for `@controller.view_assigns.fetch(key)`. Add `"/my/password"` to the signed-in list in `ad_eligibility_test.rb`.

- [ ] **Step 3: Run them and see them fail**

`bin/rails test test/controllers/books/my/passwords_controller_test.rb` — fails on the missing route.

- [ ] **Step 4: Implement**

- Route: `get "my/password", to: "books/my/passwords#show", as: :books_my_password`.
- Controller: same `Cacheable`, layout and two `before_action`s as `Books::My::ProfilesController`.
- `@social_provider_label = Services::AuthProviderRegistry.all.dig(current_user.external_provider, "label")`
- `@account_email = current_user.provider_data&.dig("password", "email").presence || current_user.email`
- View, title "Change password", shape `:narrow`:
  - Social: "You sign in with Google, so there's no password to change here." with the label.
  - Form: `@account_email` as text; a hidden-from-view `autocomplete="username"` input holding it; "Current password" (`autocomplete="current-password"`); "New password" (`autocomplete="new-password"`, `minlength="6"`, help text "At least 6 characters."); a "Show" button; submit button "Change password"; button "Email me a reset link" after the text "Forgot your current password?".
- Menu: `Change password` link in its own `li`, after the spacer `li` and directly above Logout.
- `account-menu.spec.ts`: add `'Change password'` after `'Recommendations'` in the expected list.

- [ ] **Step 5: Run the tests and see them pass**

`bin/rails test test/controllers/books/my/passwords_controller_test.rb test/integration/books/ad_eligibility_test.rb test/lint` — 0 failures.

- [ ] **Step 6: Commit** — `Books: change password page and menu item`

---

### Task 2: Changing the password in the browser

**Files:**
- Modify: `app/javascript/services/auth_providers/email_provider.js`, `app/javascript/manifests/books_web.js`, `app/views/books/my/passwords/show.html.erb`
- Create: `app/javascript/controllers/books/change_password_controller.js`, `e2e/tests/books/account/change-password.spec.ts`
- Docs: `docs/features/authentication.md`, `docs/manifest.yml`

**Interfaces:**
- Consumes: `books_my_password_path`, `@account_email`, and the form from Task 1; `loadFirebase(src)`; `emailProvider.sendPasswordReset(email)`.
- Produces: `async EmailProvider#changePassword(email, currentPassword, newPassword)`: `signInWithEmailAndPassword`, then `updatePassword(result.user, newPassword)`. Resolves with nothing. Rethrows Firebase errors with `code` intact. Dispatches no events and contacts Rails not at all.
- Stimulus id `books--change-password`; values `email: String`, `firebaseSrc: String` (from `asset_path("firebase-auth.js")`); actions `submit`, `sendReset`, `toggleVisibility`.

- [ ] **Step 1: Write the failing browser tests**

Stub `https://identitytoolkit.googleapis.com/v1/accounts:*` with `page.route`, for `signInWithPassword`, `lookup`, `update` and `sendOobCode`. The fake `idToken` must be a well-formed unsigned JWT with `sub`, `iat` and a future `exp`, because the SDK decodes it. Errors are HTTP 400 with `{error: {code: 400, message: "<CODE>"}}`. Record every request body.

| Test | Stub | Assert |
|---|---|---|
| changes the password | all succeed | "Your password has been changed."; both fields empty; `update` body has the new password; no request to `/auth/sign_in`; still signed in after a reload |
| wrong current password | sign-in `INVALID_LOGIN_CREDENTIALS` | "Your current password is incorrect."; no `update` request; button enabled |
| new password refused | update `WEAK_PASSWORD` | "Password must be at least 6 characters." |
| too many attempts | sign-in `TOO_MANY_ATTEMPTS_TRY_LATER` | "Too many failed attempts. Please try again later." |
| spaces are kept | all succeed; type `" old pass "` and `" new pass "` | both bodies carry the exact strings |
| network failure | sign-in route aborted | "Something went wrong. Please try again."; button enabled |
| bundle fails to load | abort `**/firebase-auth*.js` | "Something went wrong. Please try again."; button enabled |
| submit without JavaScript | context with `javaScriptEnabled: false` | the submit button is disabled |
| reset link | `sendOobCode` succeeds | "We sent a reset link to <email>. Check your junk folder if it doesn't arrive."; body has `requestType: "PASSWORD_RESET"` and that email |
| Show toggle | none | the new-password input switches between `password` and `text` |

- [ ] **Step 2: Run them and see them fail**

Check that port 3000 is free or yours (AGENTS.md), then `yarn build:all` and start `bin/rails server`.
`yarn test:e2e --project=books-account tests/books/account/change-password.spec.ts` — fails: nothing handles the submit.

- [ ] **Step 3: Implement**

- `changePassword` as in Interfaces, with a comment on why it is not `signIn` (that replaces the Rails session) and why it signs in again (Firebase may have forgotten the reader, and wants a recent sign-in).
- Controller: the submit button is `disabled` in the markup and enabled in `connect()`. Submit prevents default, clears the old message, disables both buttons, and enables them in `finally`. Do not trim passwords.
- Codes to messages; everything else is "Something went wrong. Please try again.":
  - `auth/invalid-credential`, `auth/wrong-password`, `auth/user-not-found` → "Your current password is incorrect."
  - `auth/weak-password` → "Password must be at least 6 characters."
  - `auth/too-many-requests` → "Too many failed attempts. Please try again later."
- One message element with `role="status"` and `aria-live="polite"`, written with `textContent`, switching between `alert-success` and `alert-error`.
- Register in `books_web.js` in alphabetical order, after `category-search`.
- Docs: a "Changing a password" section in `authentication.md` (page, who sees the form, why it bypasses `/auth/sign_in`, other devices stay signed in) plus the new files in its tables; mention it in the manifest summary.

- [ ] **Step 4: Run the tests and see them pass**

`yarn build:all`, then the Step 2 command plus `tests/books/account/account-menu.spec.ts`, `tests/books/member/account-menu.spec.ts` (`--project=books-member`) and `tests/books/email-auth.spec.ts` (`--project=books`). All pass.

- [ ] **Step 5: Check against real Firebase**

In a one-off script outside the repo, sign in as the Playwright `USER` account, open `/my/password` with no stubs, and "change" the password to the **same** password. Expect "Your password has been changed." This proves Firebase accepts the call and leaves the account as it was. Never print the password.

- [ ] **Step 6: Full checks and commit**

`bin/rails test` and `bundle exec standardrb` are clean, with no new warnings. Commit: `Books: change the password through Firebase`.
