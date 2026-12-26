# Environment Variables Reference

This document lists all environment variables required for production deployment of The Greatest application.

## Required Variables

### Rails Configuration

#### RAILS_ENV
- **Description**: Rails environment setting
- **Required**: Yes
- **Value**: `production`
- **Used By**: web, worker

#### RAILS_MASTER_KEY
- **Description**: Master key for encrypted credentials
- **Required**: Yes
- **Location**: Generated via `rails credentials:edit`
- **Used By**: web, worker
- **Security**: Never commit this value

#### SECRET_KEY_BASE
- **Description**: Secret key for Rails session verification
- **Required**: Yes
- **Generate**: `rails secret`
- **Used By**: web, worker
- **Security**: Never commit this value

### Database Configuration

#### POSTGRES_HOST
- **Description**: PostgreSQL server hostname or IP
- **Required**: Yes
- **Example**: `postgresql.example.com` or `10.0.0.5`
- **Used By**: web, worker

#### POSTGRES_PORT
- **Description**: PostgreSQL server port
- **Required**: No
- **Default**: `5432`
- **Used By**: web, worker

#### POSTGRES_DATABASE
- **Description**: PostgreSQL database name
- **Required**: Yes
- **Example**: `the_greatest_production`
- **Used By**: web, worker

#### POSTGRES_USER
- **Description**: PostgreSQL username
- **Required**: Yes
- **Example**: `the_greatest`
- **Used By**: web, worker

#### POSTGRES_PASSWORD
- **Description**: PostgreSQL password
- **Required**: Yes
- **Used By**: web, worker
- **Security**: Never commit this value

#### POSTGRES_SSLMODE
- **Description**: libpq TLS mode for the primary database connection (`disable`, `prefer`, `require`, `verify-ca`, `verify-full`)
- **Required**: No
- **Default**: unset, which leaves the driver's default (`prefer`)
- **Used By**: web, worker

#### LEGACY_BOOKS_SSLMODE
- **Description**: libpq TLS mode for the `legacy_books` connection. Does not fall back to `POSTGRES_SSLMODE`; set it separately.
- **Required**: No
- **Default**: unset, which leaves the driver's default (`prefer`)
- **Used By**: web, worker

#### Production values for the Postgres server

In production `POSTGRES_HOST` is the Postgres server's address (`docs/features/postgres-server.md`), with
`POSTGRES_PORT=6543`, `POSTGRES_SSLMODE=require`, `POSTGRES_USER=the_greatest` and `POSTGRES_DATABASE=the_greatest`.
The `legacy_books` connection reads `LEGACY_BOOKS_HOST`, `LEGACY_BOOKS_PORT`, `LEGACY_BOOKS_DATABASE` (`tgb`),
`LEGACY_BOOKS_USER` (`tgb_reader`), `LEGACY_BOOKS_PASSWORD` and `LEGACY_BOOKS_SSLMODE`. Host, port, user and
password fall back to the `POSTGRES_*` values when unset, and `LEGACY_BOOKS_DATABASE` defaults to
`the_greatest_books`. Before changing any `POSTGRES_*` value, set all five (`LEGACY_BOOKS_HOST`, `_PORT`, `_USER`,
`_PASSWORD`, `_DATABASE`) explicitly to today's values, or the legacy connection moves with the primary one.

The server itself is configured from `secrets/.env.postgres` (SOPS), not from this file. Its shape is
`deployment/postgres/.env.postgres.example`:

| Variable | Meaning |
|---|---|
| `POSTGRES_CLIENTS` | `role database address` entries separated by semicolons; also the firewall allowlist |
| `POSTGRES_SUPERUSER_PASSWORD`, `POSTGRES_THE_GREATEST_PASSWORD`, `POSTGRES_TGB_APP_PASSWORD`, `POSTGRES_TGB_READER_PASSWORD` | One per role; `openssl rand -hex 32` |
| `PGBACKREST_REPO_BUCKET`, `_ENDPOINT`, `_REGION`, `_PATH`, `_KEY`, `_KEY_SECRET` | The R2 backups bucket and the server's R2 token (Object Read & Write on that bucket only). Endpoint `<account id>.r2.cloudflarestorage.com` with no scheme, region `auto`, key = the token's id, secret = the SHA-256 of its value. The bucket's lock and lifecycle rules come from `deployment/postgres/bin/setup-r2.sh` |
| `PGBACKREST_CIPHER_PASS` | Encrypts the repo; losing it loses the backups |
| `HC_PG_BACKUP`, `HC_PG_HEALTH` | healthchecks.io ping URLs |
| `POSTGRES_BOOTSTRAP`, `POSTGRES_ALLOW_RESTART` | Not set normally; see the runbook |

### Redis Configuration

#### REDIS_URL
- **Description**: Redis connection URL
- **Required**: No
- **Default**: `redis://redis:6379/1`
- **Format**: `redis://host:port/db`
- **Used By**: web, worker

### OpenSearch Configuration

#### OPENSEARCH_URL
- **Description**: The search server, with this app's login in the URL. Production:
  `https://the_greatest_app:<OPENSEARCH_APP_PASSWORD>@<search server IPv4>:9200` (the password is in
  `secrets/.env.opensearch`). Development: `http://localhost:9200`.
- **Required**: Yes
- **Used By**: web, worker
- **Runbook**: `docs/features/opensearch-server.md`

#### OPENSEARCH_SSL_VERIFY
- **Description**: Set to `false` in production: the search server presents a certificate it generated
  itself, so there is no CA to verify it against. Any other value, or unset, verifies normally.
- **Required**: Production only
- **Example**: `false`
- **Used By**: web, worker

### Home server data services

#### OPEN_LIBRARY_SERVICE_URL
- **Description**: Open Library data service base URL
- **Required**: Yes, for books imports
- **Value**: `https://ol-api.thegreatestbooks.org`
- **Used By**: web, worker

#### PAGE_FETCHER_SERVICE_URL
- **Description**: Page fetcher service base URL
- **Required**: Yes, for page fetches
- **Value**: `https://page-fetcher.thegreatestbooks.org`
- **Used By**: web, worker

#### WORLDCAT_SERVICE_URL
- **Description**: WorldCat lookup service base URL
- **Required**: Yes, for the WorldCat genre backfill
- **Value**: `https://worldcat-api.thegreatestbooks.org`
- **Used By**: web, worker

#### CLOUDFLARE_ACCESS_CLIENT_ID / CLOUDFLARE_ACCESS_CLIENT_SECRET
- **Description**: The `prod-rails` Access service token, sent by all three clients (docs/features/home-server.md)
- **Required**: Yes, both, in production; neither in development
- **Used By**: web, worker
- **Security**: Never commit; lives in `secrets/.env.production`

### Private import storage

#### PRIVATE_IMPORTS_STORAGE_BUCKET / PRIVATE_IMPORTS_STORAGE_ACCESS_KEY_ID / PRIVATE_IMPORTS_STORAGE_SECRET_ACCESS_KEY
- **Description**: The private R2 bucket behind the `private_imports` service in `config/storage.yml`: Goodreads page HTML now, uploaded Goodreads exports from import increment 6. Never the public `cloudflare` bucket, because exports carry members' reviews. Use an R2 token scoped to this bucket only.
- **Required**: Yes, before anything fetches Goodreads pages in production. Unset, the app still boots, but every page store fails.
- **Used By**: web, worker
- **Security**: Never commit; lives in `secrets/.env.production`

#### PRIVATE_IMPORTS_STORAGE_ENDPOINT
- **Description**: The bucket's S3 endpoint
- **Required**: No; defaults to `STORAGE_ENDPOINT` (the same R2 account)
- **Used By**: web, worker

### Recommendations store

#### RECOMMENDATIONS_R2_ACCESS_KEY / RECOMMENDATIONS_R2_SECRET_KEY / RECOMMENDATIONS_R2_BUCKET
- **Description**: The private R2 bucket the collaborative-filtering loop uses as a mailbox (`docs/features/recommendations.md`, "Collaborative signal"): Rails writes the nightly positive-pair export there and reads the model the home server publishes. Its own bucket, holding nothing else, in the same R2 account as the other buckets (see `RECOMMENDATIONS_R2_ENDPOINT`). The home server's trainer uses the same bucket through `RECOMMENDATIONS_R2_*` in `secrets/home-server.env`.
- **Required**: No. With all three unset, `Recommendations::ExportInteractionsJob` and `Recommendations::LoadModelJob` log "recommendations store not configured; skipping" and do nothing; with only some set, they raise. The recommendations page works either way (no model loaded means no collaborative signal). Set all three when the bucket exists (done in production; `docs/launch-todo.md`, section 6).
- **Used By**: worker (Sidekiq cron), rake
- **Security**: Never commit; lives in `secrets/.env.production`. Use a token scoped to this bucket, with object read and write (Rails writes exports and reads models; one bucket cannot split that by prefix).

#### RECOMMENDATIONS_R2_ENDPOINT
- **Description**: The bucket's S3 endpoint, `https://<account id>.r2.cloudflarestorage.com`
- **Required**: No; defaults to `STORAGE_ENDPOINT` (the same R2 account), exactly as `PRIVATE_IMPORTS_STORAGE_ENDPOINT` does
- **Used By**: worker, rake

### Legacy bucket (read-only)

#### LEGACY_R2_ACCOUNT_ID / LEGACY_R2_BUCKET / LEGACY_R2_ACCESS_KEY / LEGACY_R2_SECRET_KEY
- **Description**: Read-only access to the old TheGreatestBooks R2 bucket. `books:goodreads_replay:load` downloads the legacy Goodreads uploads from it (onto the private imports bucket above), as the one-time `data_migration:book_images` did for covers. The endpoint is `https://<LEGACY_R2_ACCOUNT_ID>.r2.cloudflarestorage.com`.
- **Required**: Only to run the replay loader; unset, it fails on its first download. Nothing else needs them.
- **Used By**: rake (worker container)
- **Security**: Never commit; lives in `secrets/.env.production`. Use a read-only token.

### SSL Certificate Configuration

#### CLOUDFLARE_API_TOKEN
- **Description**: Cloudflare API token with DNS edit permissions
- **Required**: Yes (for certificate generation/renewal)
- **Used By**: generate-certs.sh, renew-certs.sh
- **Permissions**: Zone:DNS:Edit
- **Security**: Never commit this value

### Nginx Template Variables

These variables are used by nginx's built-in template system for environment variable substitution. The official nginx Docker image automatically processes templates in `/etc/nginx/templates/` and outputs to the directory specified by `NGINX_ENVSUBST_OUTPUT_DIR`:

#### WEB_HOST
- **Description**: Internal hostname of Rails web service
- **Required**: Yes
- **Default**: `web`
- **Used By**: nginx

#### WEB_PORT
- **Description**: Internal port of Rails web service
- **Required**: Yes
- **Default**: `80`
- **Used By**: nginx

#### CERT_PATH
- **Description**: Base path for SSL certificates
- **Required**: Yes
- **Default**: `/etc/letsencrypt/live`
- **Used By**: nginx

#### KEY_PATH
- **Description**: Base path for SSL private keys
- **Required**: Yes
- **Default**: `/etc/letsencrypt/live`
- **Used By**: nginx

#### NGINX_ENVSUBST_OUTPUT_DIR
- **Description**: Output directory for processed nginx templates
- **Required**: Yes
- **Value**: MUST be `/etc/nginx/sites-enabled`, which `docker-compose.prod.yml` sets
- **Used By**: nginx built-in templating system
- **Note**: The official nginx image's own default is `/etc/nginx/conf.d`, which our `nginx.conf` does not include. Leaving the variable unset starts nginx with no site servers.

## Optional Variables

### Rails Performance

#### RAILS_MAX_THREADS
- **Description**: Threads per Puma process (`config/puma.rb`). Ruby runs one thread at a time per process,
  so more threads past a handful add waiting, not throughput; add processes with `WEB_CONCURRENCY` instead.
- **Required**: No
- **Default**: `3` (`config/puma.rb`)
- **Production**: `5`

#### WEB_CONCURRENCY
- **Description**: Number of Puma worker processes. Puma reads it itself; `config/puma.rb` does not mention it.
  Each process can use about one CPU and takes roughly 0.8 GB.
- **Required**: No
- **Default**: unset, which runs Puma in single mode (one process)
- **Production**: `5`, on 8 dedicated CPUs with the Sidekiq worker fenced to 2 of them
  (`docker-compose.prod.yml`). Keep processes below the CPUs left for web.

### Sidekiq Configuration

#### SIDEKIQ_CONCURRENCY
- **Description**: Threads for Sidekiq's main queues (`critical`, `default`, `low`, `author_chain`), read by
  `config/sidekiq.yml`. The `serial`, `goodreads_fetch`, `publisher_fetch` and `evidence` capsules add one thread each on top.
  The database pool (`config/database.yml`) grows to at least this plus 5, so every thread gets a connection.
- **Required**: No
- **Default**: `5`
- **Recommended**: `10` for a new setup. `25` suits bulk runs whose jobs mostly wait on a remote API, such as the
  Goodreads re-import's matching (`docs/launch-todo.md` section 3.2). Production runs at `25` and stays there until
  the books cutover (Shane, 2026-11-26). Check Postgres headroom (`max_connections` 200) before going much higher.

#### SIDEKIQ_ADMIN_USERNAME / SIDEKIQ_ADMIN_PASSWORD
- **Description**: Basic-auth credentials for the Sidekiq dashboard at `/sidekiq-admin`
  (answers on every domain)
- **Required**: Yes in production, or the dashboard is unreachable
- **Default**: none. If either is blank, every login is refused (`SidekiqWebAuth`) — the
  dashboard fails closed, never open

### Publisher intake

#### PUBLISHER_INTAKE_SOURCES
- **Description**: Comma-separated catalog source keys the weekly publisher intake run reads (for example `hachette_us,macmillan_us`). Whitespace and duplicates are ignored.
- **Required**: No
- **Default**: empty, so the intake does nothing
- **Used By**: web, worker (the admin screen's Enabled column is computed in the web process)

#### PUBLISHER_INTAKE_FETCH_INTERVAL
- **Description**: Seconds from one publisher page fetch start to the next. A value that is not a whole number falls back to the default and logs a warning.
- **Required**: No
- **Default**: `10`
- **Used By**: worker

#### PUBLISHER_INTAKE_DAILY_FETCH_CAP
- **Description**: Publisher page fetches reserved per UTC day. A value that is not a whole number falls back to the default and logs a warning.
- **Required**: No
- **Default**: `2000`
- **Used By**: web, worker (the admin screen shows the cap)

### Application Features

Firebase's project ID is **not** an environment variable. It is hardcoded in
`config/initializers/firebase.rb` (and must match the value compiled into the
public JS bundle), specifically so a wrong or stale value in a deployment
`.env` can never diverge from what the app actually verifies tokens against.
Do not add a `FIREBASE_PROJECT_ID` entry back here or to any `.env` file.

#### FIREBASE_API_KEY
- **Description**: Firebase API key
- **Required**: Yes (if using Firebase Auth)
- **Security**: Can be public (client-side)

#### FIREBASE_SERVICE_ACCOUNT_KEY
- **Description**: Base64-encoded JSON key for a GCP service account with the
  `firebaseauth.users.get` permission on the `the-greatest-books` project.
  Used to call Identity Toolkit `accounts:lookup` and read the email Firebase
  keeps on an account's provider record but does not put in the ID token.
- **Required**: Yes. Without it, any sign-in whose `auth_uid` does not already
  match a user is refused — that is new sign-ups and anyone adding a provider.
- **Format**: `base64 -w0 service-account.json`
- **Used By**: web
- **Security**: A real credential, unlike `FIREBASE_API_KEY`. Never commit it;
  manage via SOPS — see `deployment/SECRETS.md`.

#### WIKIMEDIA_CONTACT
- **Description**: Contact in the User-Agent the app sends to Wikidata and Wikipedia (author enrichment). The Wikimedia User-Agent policy requires one; use the site URL -- this project never sends an email address to Wikimedia.
- **Default**: `https://thegreatestbooks.org`
- **Required**: No
- **Used By**: Sidekiq (the author enrichment jobs)

#### BOOKS_AUTHOR_DUPLICATE_CHECKS_ENABLED
- **Description**: Turns on the scheduled author duplicate checks (`docs/features/import-finder.md`,
  "Author duplicate checks"). `1` or `true`: every five minutes the app queues the authors whose
  duplicate check is due, and a daily job raises pairs from Goodreads data. Each check makes one to
  three AI calls. Unset: nothing runs by itself; `bin/rails "books:author_duplicates:check[...]"` still works.
- **Default**: off
- **Required**: No. Production: `1` since 2026-12-18 (`docs/launch-todo.md` section 4, step 40).
- **Used By**: Sidekiq

#### BOOKS_IMPORT_AUTHOR_LIST_CHECK
- **Description**: Turns on the author list check in the books importer (`docs/features/import-finder.md`,
  "The four stages"). Before a book is created, the finder asks an AI whether the incoming book is one of the books we
  hold by its author. Off unless this is `1` or `true` (any case); unset means off. Off: the finder makes no such call
  and answers as it did before the check existed. Restart the web and Sidekiq containers after changing it.
- **Default**: off
- **Required**: No. Production: `0`. It ran from 2026-12-19 to 2026-12-22 and 32 of its 55 matches were wrong, mostly
  new releases requested without a year that the AI took for retitled editions of older books. Off for good by the
  owner's decision on 2026-12-22: the author duplicate check finds the same duplicates after the book is created, and
  an agent verifies each one. Do not turn it on without new measurements
  (`docs/data-quality/author-duplicate-checks.md`, "What happened in production").
- **Used By**: Sidekiq (imports, book requests and the list wizard all match in jobs)

#### BOOKS_ADS_ENABLED
- **Description**: The books AdSense kill switch (`docs/features/books-ads.md`). `1` renders the ad
  config on books pages in production; anything else renders none. Pages are edge-cached, so after
  changing it, deploy and purge the books cache (or wait up to 24 hours).
- **Default**: off
- **Required**: No. Production: `1` since 2026-12-11, to test on `new.thegreatestbooks.org` before launch
  (`docs/launch-todo.md` §5.2).
- **Used By**: web

#### BOOKS_ADS_GRID_SLOT
- **Description**: AdSense slot id of the `books-grid-row` Display unit, the one ad row in book grids.
  Unset in production means no grid row. Not a secret (it is in the page HTML).
- **Value**: `6809364507`
- **Used By**: web

#### BOOKS_ADS_REAL_LOAD_AFTER_SECONDS
- **Description**: For visitors who are not members, the first link click this many seconds after
  AdSense last loaded is a real page load, so Auto ads run again. `0` makes every click a real load.
  A value that is not a whole number falls back to the default.
- **Default**: `180`
- **Required**: No
- **Used By**: web

### Stripe Billing

For the full production setup sequence these variables are part of — registering webhook
endpoints, excluding them from Cloudflare's managed challenge, labelling the live prices, and
verifying each step — see `docs/guides/stripe-account-setup.md`.

#### STRIPE_SECRET_KEY
- **Description**: Stripe API secret key for server-side operations
- **Required**: Yes (if using Stripe billing)
- **Format**: Starts with `sk_live_` in production, `sk_test_` in development
- **Used By**: web, worker
- **Security**: Never commit this value; never use a live key in non-production environments

#### STRIPE_WEBHOOK_SECRET
- **Description**: Webhook signing secret(s) for Stripe event verification
- **Required**: Yes (if processing Stripe webhooks)
- **Important**: This differs between a dashboard endpoint and the `stripe listen` CLI tool. Using the wrong one is the most common signature-verification failure. Use the value from your Stripe dashboard endpoint for production and staging.
- **Used By**: web
- **Security**: Never commit this value

Accepts a **comma-separated list** of signing secrets. Stripe issues one secret
per registered endpoint, and production registers two — one per host
(`thegreatestmusic.org` and `thegreatest.games`) — so both must be present or
every delivery to the second endpoint returns 400 and Stripe eventually disables
it. Local development uses a single secret, the one `stripe listen` prints.

Rotating a secret uses the same mechanism: run with old and new configured
together until the rotation completes, then drop the old one.

#### STRIPE_LIVEMODE
- **Description**: Whether to use live Stripe keys and process real charges
- **Required**: Yes
- **Values**: `true` for production with live keys, `false` for test/sandbox keys
- **Default**: `false`
- **Used By**: web, worker
- **Guard**: The application refuses to boot if a live key (`sk_live_*`) is provided with `STRIPE_LIVEMODE=false`

### Error tracking

#### SENTRY_DSN
- **Description**: The address of the Sentry project that receives exceptions from page and API
  requests. See `docs/features/error-tracking.md`.
- **Required**: No. Without it, or with a malformed value, the app boots and reports nothing; a
  malformed value logs `SENTRY_DSN is not a usable DSN`.
- **Used By**: web. The worker has the variable but never starts Sentry.
- **Security**: It can only submit events, but anyone holding it can use up the Sentry quota.
  Managed via SOPS; never commit the value.
- **Note**: `SENTRY_RELEASE` is not set here. The image build sets it to the git commit.

### Email Configuration

#### SENDGRID_API_KEY
- **Description**: SendGrid API key, used as the SMTP password. The SMTP *username* is the literal
  string `apikey` and is not configurable.
- **Required**: Yes
- **Used By**: web, worker
- **Security**: Never commit this value. Managed via SOPS — see `deployment/SECRETS.md`.
- **Note**: A missing key does **not** fail loudly. The app boots normally — deliberately, since
  raising while `config/environments/production.rb` is still loading would crash-loop the web
  container under `bin/docker-entrypoint`'s `bash -e` and take all four sites down. Instead,
  `production.rb`'s guard skips calling `MailDeliverySettings.sendgrid_smtp` entirely when the key
  is absent, so its `MissingApiKey` raise never runs; `smtp_settings` becomes `{}` and the `mail`
  gem falls back to its own default of `localhost:25`, so every send then fails with a bare SMTP
  connection error that names neither `SENDGRID_API_KEY` nor `MissingApiKey`. The signal to look
  for instead is the boot-time warning from `config/initializers/mail_delivery_check.rb`:
  `"SENDGRID_API_KEY is not set; outbound mail will fail at send time"`.

#### MAIL_FROM_ADDRESS
- **Description**: The envelope from-address for all outbound mail. Currently
  `contact@thegreatestbooks.org`. Must be an address SendGrid recognises as a verified Sender
  Identity: if it is not, SendGrid rejects the send outright with an SMTP error, rather than
  delivering it anywhere.
- **Required**: Yes
- **Used By**: web, worker
- **Note**: One address serves every site the membership covers — books, music and games —
  deliberately. Music and games mail therefore sends from a `thegreatestbooks.org` address. SendGrid
  authenticates a *sending domain*, and only that one is set up; a per-site address would mean
  maintaining authentication and DNS for each domain, for no gain the recipient can see. The
  *display name* varies per site ("The Greatest Books", "The Greatest Music", ...) — see
  `app/lib/mail_branding.rb`.
- **Two failure modes, and they look nothing alike**: an address with no verified Sender Identity is
  **rejected** by SendGrid with a visible SMTP error. An address that *is* verified but whose domain
  authentication is incomplete or whose DNS has not propagated sends successfully and is likely
  filed as **spam** — silently, with nothing in the app reporting it. Only the second one requires
  checking the recipient's spam folder to detect.

#### ADMIN_NOTIFICATION_EMAIL
- **Description**: Recipient for administrative notifications and the `mail:smoke` test email.
- **Required**: Yes
- **Used By**: web, worker

#### MEMBERSHIP_EMAIL_SCOPE
- **Description**: Which memberships and donations this app is allowed to email about. See
  `app/lib/membership_email_scope.rb`.
- **Required**: No
- **Default**: `own_only`
- **Used By**: web, worker

  > **Before setting this to `all`, run `bin/rails billing:backfill_email_stamps` first — every
  > time, no exceptions. Doing this in the other order, or skipping the backfill, mails a welcome to
  > every legacy member on the account at the next nightly sweep.** This is the single most
  > damaging mistake available in this subsystem.
  >
  > Why: `Services::Billing::MembershipNotifier` derives email *eligibility*, not just its
  > once-only guard, from the membership's own `welcome_email_sent_at` column — any membership that
  > currently grants access (`trialing`/`active`) and has a nil stamp is owed a welcome
  > (`docs/features/email.md`'s "Durable eligibility, not transition-driven"). The instant this
  > scope opens to `all`, "owed" includes every legacy membership on the shared Stripe account,
  > because this app never welcomed any of them — their `welcome_email_sent_at` has been `nil`
  > since the account-wide migration. `bin/rails billing:backfill_email_stamps`
  > (`Services::Billing::BackfillEmailStamps`) stamps `welcome_email_sent_at`/`ended_email_sent_at`
  > on every row this scope currently blocks (`origin_domain` blank) *before* the scope opens, so
  > there is nothing left owed once it does. It is additive and idempotent — safe to run more than
  > once, and it never sends anything itself — but it must run **before**, never after, this
  > variable is set to `all`.

- **Values**:
  - `own_only` — email only about memberships and donations **this app sold**. Correct while the
    legacy books app is live, because legacy still emails its own subscribers, and both apps'
    webhook endpoints receive every event on the one shared Stripe account — without this scope, a
    legacy subscriber would get the same welcome or cancellation email twice, once from each app.
  - `all` — email about everything on the account, legacy-sold memberships and donations included.
    **Set this at legacy cutover, and only after `bin/rails billing:backfill_email_stamps` has
    already been run** (see above) — otherwise every legacy-era membership — including the entire
    account-wide migration, which predates checkout and carries no `origin_domain` — will silently
    never receive a cancellation email from anyone again, since legacy will have stopped running.
  - Any unrecognised value (a typo, an empty string that isn't literally unset) is treated as
    `own_only`, deliberately: the failure direction matters more than convenience. A misconfigured
    value must never silently start double-emailing paying customers; it should just look like the
    switch was never flipped.

## Example .env File

```bash
# Rails
RAILS_ENV=production
RAILS_MASTER_KEY=your_master_key_here
SECRET_KEY_BASE=your_secret_key_base_here

# Database
POSTGRES_HOST=postgresql.example.com
POSTGRES_PORT=5432
POSTGRES_DATABASE=the_greatest_production
POSTGRES_USER=the_greatest
POSTGRES_PASSWORD=your_postgres_password_here

# Redis
REDIS_URL=redis://redis:6379/1

# OpenSearch
OPENSEARCH_URL=https://the_greatest_app:your_app_password@203.0.113.50:9200
OPENSEARCH_SSL_VERIFY=false

# SSL Certificates
CLOUDFLARE_API_TOKEN=your_cloudflare_token_here

# Nginx (docker-compose sets these by default; NGINX_ENVSUBST_OUTPUT_DIR must stay
# /etc/nginx/sites-enabled, the image default conf.d is not included by nginx.conf)
NGINX_ENVSUBST_OUTPUT_DIR=/etc/nginx/sites-enabled
WEB_HOST=web
WEB_PORT=80
CERT_PATH=/etc/letsencrypt/live
KEY_PATH=/etc/letsencrypt/live

# Firebase (if using Firebase Auth)
# FIREBASE_PROJECT_ID is not read by the app — it's hardcoded in
# config/initializers/firebase.rb. Do not set it here.
FIREBASE_API_KEY=your_firebase_api_key_here

# Stripe Billing
STRIPE_SECRET_KEY=sk_live_your_stripe_secret_key_here
STRIPE_WEBHOOK_SECRET=whsec_music_endpoint_secret,whsec_games_endpoint_secret  # one per registered endpoint
STRIPE_LIVEMODE=true

# Error tracking (optional)
SENTRY_DSN=https://your_public_key@o0.ingest.us.sentry.io/0

# Email Configuration
SENDGRID_API_KEY=SG.your_sendgrid_api_key_here
MAIL_FROM_ADDRESS=contact@thegreatestbooks.org
ADMIN_NOTIFICATION_EMAIL=you@example.com
# MEMBERSHIP_EMAIL_SCOPE=own_only  # optional; run `bin/rails billing:backfill_email_stamps` BEFORE setting to "all" at legacy cutover — see above

# Performance Tuning (optional)
RAILS_MAX_THREADS=5
WEB_CONCURRENCY=5
SIDEKIQ_CONCURRENCY=10
```

## Generating Secrets

### RAILS_MASTER_KEY
Generated automatically when running:
```bash
rails credentials:edit
```
The key is stored in `config/master.key` (never commit this file).

### SECRET_KEY_BASE
Generate a new secret:
```bash
rails secret
```

### CLOUDFLARE_API_TOKEN
1. Log in to Cloudflare Dashboard
2. Go to My Profile > API Tokens
3. Create Token
4. Use "Edit zone DNS" template
5. Select specific zones or all zones
6. Copy token (shown only once)

## Security Best Practices

1. **Never commit secrets**: Use `.gitignore` to exclude `.env` files
2. **Use strong passwords**: Generate with `openssl rand -hex 64`
3. **Rotate regularly**: Change database passwords and API tokens periodically
4. **Limit permissions**: Use least-privilege principle for database users and API tokens
5. **Encrypt at rest**: Use encrypted storage for backup credentials
6. **Audit access**: Review who has access to production secrets

## Loading Environment Variables

### Docker Compose
Variables are automatically loaded from `.env` file in the same directory as `docker-compose.prod.yml`.

### Manual Loading
```bash
export $(grep -v '^#' .env | xargs)
```

### Verify Variables
```bash
docker compose -f docker-compose.prod.yml exec web env | grep POSTGRES
docker compose -f docker-compose.prod.yml exec web env | grep RAILS
```

## Troubleshooting

### Missing Variables
If a container fails to start due to missing variables:
```bash
docker compose -f docker-compose.prod.yml logs web
```

Look for errors like:
```
ERROR: Missing required environment variable: POSTGRES_PASSWORD
```

### Variable Not Updating
After changing `.env`:
```bash
docker compose -f docker-compose.prod.yml down
docker compose -f docker-compose.prod.yml up -d
```

### Database Connection Fails
Verify database variables:
```bash
docker compose -f docker-compose.prod.yml exec web bin/rails runner "puts ActiveRecord::Base.connection.execute('SELECT version()').first"
```
