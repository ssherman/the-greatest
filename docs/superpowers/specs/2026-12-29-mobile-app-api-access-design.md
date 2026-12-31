# A way into the API for the mobile app

Status: approved by Shane 2026-12-30. First increment of `2026-12-29-books-mobile-app-design.md`.

## Why

The iPhone app is built on `/api/v1`. Today the API cannot serve it:

- Every call needs a personal token that a member makes by hand at `/developers/tokens`.
- A person needs a paid membership to hold `books:read` at all (`Api::Scopes::READER`).
- There is no way to call it signed out.

The app is free, most of its users will not be members, and a reader must be able to browse and scan
before signing in. The API also has to stay a paid benefit for everyone who is not the app.

## Goals

- The app, and only the app, reads the catalogue signed out.
- A signed-out reader using the app normally does not meet a rate-limit error, including on a mobile
  network where thousands of phones share one address. Shane, 2026-12-30: "i just don't want anonymous
  users who use the app to run into errors because of api limits".
- A reader signs in to the app with their existing account and gets their library, member or not.
- Scripts, other apps and personal tokens behave exactly as they do today.
- Android can use all of it unchanged.

## Not goals

- Any Swift code. The trial app that first uses this is the next increment.
- New catalogue or reader endpoints (scan, reviews, recommendations and the rest come later).
- Membership differences inside the app. The first version treats every account the same.
- Stopping a determined attacker with a jailbroken phone. The bar is that using the API for free takes
  real effort and is rate limited, not that it is impossible.

**It has failed if** signed-out readers see limit errors because strangers on their network used the app,
if a non-member can script the API with a token lifted from the app and nothing slows
them down, if an existing personal token or MCP connection changes behaviour, or if a reader with an
account on the site cannot sign in to it from the app.

## Approaches

How Rails knows a request comes from the real app:

1. **Firebase App Check (picked).** The Firebase SDK in the app asks Apple (App Attest) to vouch for the
   app and gets a short-lived signed token. Rails checks the signature with Google's public keys, the
   same kind of check `JwtValidationService` already does for sign-in tokens. One mechanism covers
   iPhone now and Android (Play Integrity) later. No cost. The token names the app, not the phone, so it
   cannot be a rate-limit key; the guest pass below supplies one.
2. Apple App Attest directly. Rails verifies Apple's attestations itself and keeps a key per install,
   which would give a per-install rate-limit key. Android then needs a second, different mechanism, and
   Rails takes on attestation parsing that App Check does for us.
3. A secret built into the app. Anyone can extract it in minutes. Rejected.

How a signed-in reader is recognised on each call:

1. **An app session row and an opaque token (picked).** The app trades a Firebase sign-in token for an
   app token once. Rails keeps a row, as it does for a browser session, so "the session row is the only
   source of sign-in truth" stays true and ending a reader's sessions ends the app's too.
2. The Firebase sign-in token on every request. Nothing stored, but Rails could not end a session, and
   it breaks the rule above.
3. The OAuth server built for MCP. Its tokens are bound to the MCP paths and its flow is a browser page,
   which the app is not using.

## Design

### Two credentials

Every request from the app carries an App Check token in the `X-Firebase-AppCheck` header, and a bearer
token in `Authorization`: a guest pass when signed out, an app token when signed in.

| Request carries | Rails sees |
| --- | --- |
| A personal token or an MCP OAuth token | What it sees today. App Check is not looked at. |
| A valid App Check token and a valid guest pass | An app guest: that install of the app. |
| A valid App Check token and a live app token | An app reader: that user. |
| A valid App Check token and no bearer token | Nobody. Only the endpoints that hand out a guest pass or an app token accept this. |
| A guest pass or an app token with no valid App Check token | 401. |
| An App Check token that fails verification, and no personal or OAuth token | 401. |

`Services::Api::Authenticator` stays the only code that decides who is calling. Guest passes and app
tokens each have their own prefix, so they are told apart from personal tokens (`tg_`) and from each
other by shape, before any database read.

App credentials work on `/api/v1` only. On `/api/mcp`, `/api/mcp/admin` and `/api/v1/admin` they are a
401, guest or reader: `Api::McpController` asks only for `books:read`, so without this rule a free
account would reach MCP, which is a paid benefit.

### Verifying App Check

A new service verifies the token as Firebase documents for a backend with no Admin SDK
(https://firebase.google.com/docs/app-check/custom-resource-backend):

- Keys from `https://firebaseappcheck.googleapis.com/v1/jwks`, cached for up to six hours.
- Header `alg` is `RS256` and `typ` is `JWT`; the signature verifies; the token has not expired.
- `iss` is `https://firebaseappcheck.googleapis.com/<project number>`.
- `aud` contains `projects/<project number>`.
- `sub` is one of the Firebase app ids in configuration.

The project number and the list of allowed app ids are configuration, not secrets. **With no app ids
configured, every App Check token is refused**, so merging this changes nothing for anyone until Shane
registers the iPhone app and the id is added.

If the keys cannot be fetched and none are cached, app requests answer 503. Verification never fails
open.

Limited-use tokens (Firebase's replay protection) are not used: they cost a call to Google on every
request. A lifted App Check token works for at most its lifetime, which stays at the one-hour default.

Enforcement is on in production and in test. In development it can be turned off in configuration so the
API can be called with curl; with it off, any `X-Firebase-AppCheck` value is accepted.

### App guest

- Holds `books:read` and nothing else.
- Has no user. `Api::Principal#user` is nil for a guest, and the code that assumes a user must handle it.
  Known places, found by reading and not exhaustive:
  - `ErrorTracking.identify` in `Api::Authentication`.
  - `Services::Api::RateLimiter.hit`.
  - `addressable_configurations` in `Api::V1::Books::BaseController`, behind every ranking-by-id read. A
    guest sees published rankings and ones their owner has shared, and no private ones.
  - `GET /api/v1/my/ranking_configurations` and `/{id}`, which ask only for `books:read`. For a guest
    these are the "sign in" 401.
  - `hide_read=true` on discover. Today a nil owner is silently ignored
    (`Books::SavedSearchQuery.read_book_ids`); for a guest it must be the "sign in" 401, by an explicit
    check.
- Rate limited per install, through the guest pass (next section), on a new `app_guest` tier. The tier
  is sized so that a person browsing and scanning does not reach it.
- A guest who calls something that needs a reader (the library, `hide_read=true`) gets a 401 with a
  code that means "sign in", not today's 403 `insufficient_scope`. The app uses it to show the sign-in
  screen.

### Guest pass

Limiting guests by network address would break the goal above: mobile networks put thousands of phones
behind one address, so any per-address limit low enough to mean something would sooner or later refuse
an innocent reader. App Check cannot help, because its token is the same for every phone. So each
install gets its own identity:

- `POST /api/v1/app/guest`, with a valid App Check token and no bearer token, answers with a guest pass
  and when it expires.
- The pass is signed by Rails and holds a random install id and its expiry, inside the
  signed payload. Nothing is stored:
  there may be far more guests than accounts, and there is nothing about a guest to keep. It lasts 90
  days. When it expires the app asks for another, without the reader noticing.
- Guest requests count on that install id.
- Two per-address limits remain, as protection against floods and not as the working limit:
  - a high ceiling on all guest requests from one address;
  - a limit on new passes from one address, so that a lifted App Check token cannot mint identities
    without bound. A phone asks for a pass about once in 90 days, so this can be far above what a busy
    network needs.
- A pass cannot be revoked on its own. Changing the signing purpose revokes all of them, and every app
  quietly fetches a new one.

Reaching either per-address limit still answers 429 with `Retry-After`. The app's side of the promise is
in the overview: it waits and retries without showing an error.

### App reader

- Holds `books:read`, `books:library:read` and `books:library:write`, whatever the account's
  membership. These are granted because the request is from the app; they do not go through
  `Api::Scopes.effective`, whose rules stay as they are for every other token.
- Never holds `books:rankings:write` or an admin scope, even when the account is an admin. A phone
  token is deliberately low-power.
- Rate limited per account on a new `app` tier, on its own counters. Today every tier counts on one
  key per account; if the app shared it, a member browsing on their phone could use up the 60 a minute
  their script or MCP connection has. App traffic therefore counts on a separate key, and a member's
  personal tokens and connectors keep their full allowance.
- The library's own daily budget (`library_changes_per_day`) applies unchanged.

### The per-IP failure window

`Api::Authentication` refuses an address before looking at any credential once it has made 60 failed
authentications in a minute, and every failure counts. Phones behind one mobile-network address would
share that window, so one misbehaving phone could lock out its neighbours.

- App Check is verified first. It needs no database read.
- A request with a valid App Check token is neither refused by that window nor counted on it. A failure
  after that point (an expired pass, an expired or unknown app token) counts on the per-address guest
  ceiling instead.
- A request whose App Check token fails verification counts on the existing failure window, like any
  other junk.

### App sessions

An app session is a row in `sessions`, the table browser sessions use, with two new columns:

- `token_digest`: SHA-256 of the app token, unique, null for browser sessions. The token itself is
  returned once and never stored, as with `ApiToken`.
- `client`: `web` (default), `ios`, `android`.

`Session::IDLE_TIMEOUT` (90 days) and `MAX_LIFETIME` (one year) apply. `last_active_at` slides at most
once a day, as it does for browsers. Whatever ends a user's sessions today ends their app sessions.

When an app token has expired the app does not show a sign-in screen: the Firebase SDK still holds the
reader's sign-in on the phone, so the app asks it for a fresh sign-in token and trades that for a new app
token. The reader signs in again only when Firebase itself says so (password changed, account disabled).

### New endpoints

All under `/api/v1/app/`, books host only, all requiring a valid App Check token.

- `POST /api/v1/app/guest`. Hands out a guest pass (see "Guest pass").
- `POST /api/v1/app/session`. Body: the Firebase ID token. Runs `Services::AuthenticationService` exactly
  as `AuthController#sign_in` does, with `signup_domain` from the host, so finding, linking and creating
  the user follow the site's rules and nothing is re-implemented. Answers with the app token, when it
  expires, and the user. Rate limited per IP at the same rate as `/auth/sign_in`.
  - Each `error_code` the service returns becomes its own `Api::Problem` code:
    `invalid_token`, `unsupported_provider`, `email_verification_required`, `ambiguous_account`,
    `account_lookup_failed`, `user_creation_failed`, `authentication_failed`. The app needs to tell them
    apart, in particular
    `email_verification_required`, which it answers by offering to resend the email through Firebase.
- `DELETE /api/v1/app/session`. Destroys the row. Signing out with a token that is already dead is a
  success, not a 401, so this action cannot go through the normal app-token check.
- `GET /api/v1/app/me`. The signed-in user: id, name, email, sign-in provider. A guest gets the
  "sign in" 401.
- `POST /api/v1/app/sign_in_hint`. Body: an email address. Answers with the social provider that
  address signs in with, or nothing, the same answer and the same rules as `AuthController#check_provider`
  (it never confirms a password account). The logic moves into one service both controllers call. Rate
  limited per IP like `check_provider`.

Password reset and email verification emails are sent by the Firebase SDK in the app, as the site's
JavaScript does today. They need nothing from Rails.

### Contract

The five endpoints are described in a new `web-app/config/api/v1/app_openapi.yaml`, served at
`GET /api/v1/app/openapi.json`, following the admin API's precedent of a separate document. Reasons:

- `/developers` and the MCP tool list are generated from the public document and must not advertise
  endpoints a member's token cannot call.
- The Swift and Kotlin clients are generated from both documents.

The public `openapi.yaml` does not change. `Api::OpenapiDocument::Operation#scope` and the MCP catalogue
require exactly one security requirement on each operation, so a second one would break MCP tool
generation. That the public operations also accept app credentials is stated once, in the app document
and in `docs/features/public-api.md`. The generated clients add both headers in one piece of request
middleware, so they need nothing from each operation's `security`.

`/developers` prints every `Api::Problem` code. The codes added here are for the app only and are left
off that page; they are documented in the app document.

Every new response is covered by `assert_api_conform`, and `contract_coverage_test.rb` is extended to the
new document.

### Logging

One line when an app session is created and one when it ends: event name, user id, client, sign-in
provider. Never the token. A refused App Check token logs the reason (expired, wrong app, bad signature)
without the token, so a misconfigured app id is visible in the log.

## Firebase and Apple setup (Shane, by hand)

Needed before the trial app can call production, not before this is merged.

1. Choose the app's bundle id (for example `com.thegreatestbooks.app`). It is permanent once the app
   is in the App Store.
2. In the Firebase console, add an iOS app with that bundle id to the existing project. Note the
   Firebase app id and the project number.
3. In the Apple developer account, create the App ID with the App Attest capability.
4. In the Firebase console, turn on App Check for the iOS app with the App Attest provider.
5. Give the project number and app id to whoever sets the configuration.

Simulators cannot pass App Attest. The trial-app increment covers Firebase's debug provider and
registering a debug token.

## Testing

- App Check verification is tested against tokens signed in the test with a throwaway RSA key and a
  stubbed key fetch, so the checks themselves run: wrong issuer, wrong audience, wrong app id, expired,
  bad signature, wrong `alg`, key fetch failing with and without a cached copy.
- Integration tests for each row of the credentials table, the guest and reader scope sets, the "sign
  in" 401, both rate-limit tiers, session expiry, and each sign-in error code.
- Guest passes: a tampered pass, an expired pass, and two installs behind one address each keeping
  their own full allowance. The last one is the test of the goal.
- Existing API tests pass unchanged. That is the evidence that personal tokens and MCP are untouched.
- No Playwright test: there is no new page.

## Rollout

1. Merge. Nothing changes: no app ids are configured.
2. Shane does the setup above; the project number and app id go into configuration.
3. The trial app (next increment) signs in against production.

The Cloudflare rules for `/api/` live in the private rules repository. Whether phone traffic needs a
change there is checked in that repository before the app is released; nothing about them is recorded
here.

## Docs

- `docs/features/public-api.md`: a section on app access (the two credentials, the two tiers, the app
  document), and the manifest summary updated to mention it.
- `docs/features/authentication.md`: app sessions in the Sessions section.

## Left to the builder

- Names: the service classes, the problem codes, the token prefix, the configuration keys.
- The numbers for the `app` and `app_guest` tiers, the per-address guest ceiling and the limit on new
  passes. Start generous; they are lines in `config/initializers/api.rb`. For scale: a member's token
  gets 60 a minute today, and one screen of the app can take several calls.
- Whether the project number and app ids are literals in Rails configuration or environment variables.
- How the key set is cached, following `JwtValidationService`.
- The exact shape of the user in the session and `me` responses.
