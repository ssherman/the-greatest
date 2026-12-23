# Sentry for exceptions visitors hit

Status: approved by Shane 2026-12-23.

## Why

An unhandled exception in production reaches the container log and nothing else. Nobody is told, and the
log rotates away. The old books site had Sentry, but it recorded a performance trace for every request
(`traces_sampler` returned `true`, which overrides the sample rate), so the quota ran out, and no alert
ever arrived.

Shane, 2026-12-22: Sentry is best for finding unhandled exceptions that users hit.

## Goals

- An email to Shane when a page or API request fails with a new error, when a fixed error comes back,
  and when one error happens a lot.
- The monthly quota survives an outage and bot traffic.
- A successful request sends nothing to Sentry.

## Not goals

- Background jobs, rake tasks, `rails runner` and the console. Jobs have their own retries and statuses.
- Browser JavaScript errors. Look at this again after a few quiet weeks.
- Performance traces, profiling, logs, metrics, session replay.
- Automatic GitHub issues. The repository is public, and the feature needs Sentry's Business plan.

**It has failed if** Shane starts ignoring the emails, the quota runs out, or pages get slower.

## Approaches

1. **Server exceptions only, through the `sentry-rails` gem (picked by Shane).** Smallest change, nothing
   added to pages. Misses errors that happen only in the browser.
2. The same plus timing for about 1% of requests. Shows slow pages, for a little extra work on those
   requests and more to look at. Can be turned on later.
3. The same plus browser errors. Catches broken buttons, but adds up to 30 KB of JavaScript and noise from
   ads and extensions.

## Design

### Where it runs

Add `sentry-ruby` and `sentry-rails` (7.3 or later), not `sentry-sidekiq`. One module, `ErrorTracking`,
owns the setup and is called from an initializer. It starts Sentry only when both are true:

- `SENTRY_DSN` is set. Development, test and CI leave it unset.
- The process is the web server. Without this check `sentry-rails` also reports failed Active Job jobs
  (our `deliver_later` mail) from the Sidekiq worker, and crashed `rails runner` commands.

A missing or malformed `SENTRY_DSN` must log a warning and never stop the app from booting.

### What it reports

Any exception that turns a page or API request into a server error. The gem already ignores 404s, bad
requests, bad CSRF tokens, unknown formats and rate limits. That list stays as it is.

Some code catches an exception and shows the visitor a failure instead. Sentry cannot see those, so
these places report the exception and otherwise behave as they do now:

| Place | What the visitor sees today |
|---|---|
| `AuthController#sign_in`, the catch-all | "Authentication failed" |
| `Services::AuthenticationService`: the catch-all, a failed account lookup, a failed account save | a sign-in error |
| `Services::Billing::EnsureCustomer`, `CreateCheckoutSession`, `CreatePortalSession` | a failed checkout or billing page |
| `Mcp::Dispatcher#dispatch` | an "internal error" tool result |

Expected refusals are not reported: an invalid token, an unsupported provider, an unverified email, an
ambiguous account. The other catch-alls in the app stay as they are.

### What a report contains

- The exception, its backtrace, the path without its query string, and the request ID, which finds the
  matching log lines.
- The site (`books`, `music`, `games`) as a tag, so the issue list can be filtered.
- The user's ID, when the request already loaded the signed-in user. Reporting never runs a query to
  find out.
- The release: the git commit of the running image.

Not sent: email address, IP address, cookies, query string, form or JSON body, database values, local
variables. Set each of these explicitly, because the gem's next major version turns most of them on.
Request headers use an allow list (user agent, content type, accept, request ID), which also drops the
referrer.

Exception messages can quote data. Before sending, mask anything that looks like an email address, and
keep only the first line of a database error, because the later lines hold row values. Do this for the
exception's causes too. A message can still quote some other value; that is accepted.

### Keeping the site fast

- Reports go out on a background thread with a short queue. When the queue is full, reports are dropped
  and the request never waits.
- Turn off tracing, session tracking, logs, metrics and local variables.
- Turn off trace propagation and the HTTP and Redis patches. By default the gem adds its own headers to
  every outgoing call, which here means Amazon, OpenAI, Stripe and the home-server services.

Measure with Sentry off and on, in one process with the app eager loaded: one public page and one signed-in
page. If the median grows by more than 1 ms, stop and bring the numbers to Shane.

### Flood cap

Each web process counts what it has sent in the current hour:

- the same error (exception class and the first line of our own code in the backtrace): at most 30
- all errors together: at most 200

Production runs five web processes, so the most Sentry can receive is 1,000 errors an hour, and 150 for
any one error. One error failing nonstop for a day uses 3,600 of the 50,000 a month. The counters live in
memory and reset on a deploy. Sentry's counts are too low during a flood; the log still has everything.

### Sentry's own setup snippet is not used

It turns on IP addresses, user details and request bodies, and writes the DSN into a public file.

### Release

The image does not contain the git commit today. `build-web-image.yml` passes it as a build argument and
the Dockerfile's final stage sets `SENTRY_RELEASE`. Set it late in the file so the build cache still works.

### Checking that it works

`bin/rails sentry:smoke`, modelled on `mail:smoke`, sends one test exception with the same settings, waits
for it to be sent, and prints the event ID. It is the one path that sends from outside the web server.

## Sentry account setup (Shane, by hand)

The exact menu names go in the feature doc, checked against Sentry's site when it is written.

1. Create a new Rails project, separate from the old site's. Turn off the old project's key: both draw on
   the same quota.
2. Put the new project's DSN in `secrets/.env.production` as `SENTRY_DSN`. A DSN can only submit events,
   but anyone holding it can use up the quota, so it stays out of the public files.
3. (An agent does this one through Sentry's MCP server.) Keep the default "High priority issues" alert, which covers new, returning and escalating issues, but
   make it email Shane by name instead of "suggested assignees". Add a second alert, also to Shane: one
   issue happens more than 50 times in an hour, at most one email a day for each issue.
4. In personal notification settings, check that the email address is verified and that issue alerts and
   quota warnings are on.
5. In project settings, turn on spike protection, "prevent storing of IP addresses" and the web crawler
   filter.
6. Set pay-as-you-go to $0, so a surprise can never become a bill.
   The account is on the Team plan. Shane thought this month's usage was gone, but on 2026-12-23 Sentry
   showed no accepted or dropped events for the organization in the last 30 days, and the old project was no
   longer listed. A test event sent before the merge settles it: if the quota were used up, Sentry would
   drop it.
7. Optional: connect Sentry's MCP server to Claude Code, so an agent can read an issue and work on it
   without publishing it.

## Testing

- Starts only in the web server with a DSN; a missing or malformed DSN still boots.
- A request that raises sends one report with the site tag and user ID. A 404 sends none.
- A report holds no email, IP, cookie, query string, body or referrer, including in the message and causes.
- The cap: the 31st copy of an error is dropped, a different error still goes through, a new hour resets it.
- Each place in the table reports, and its response to the visitor is unchanged. Expected refusals do not
  report.
- The Sentry transport is stubbed. No test sends anything.

No new page, so no Playwright test.

## Rollout

1. Shane does the account setup, including the secret. A test event sent from a development machine
   reaches his inbox, which proves the quota and the alert before anything ships.
2. Merge, which deploys.
3. Run `sentry:smoke` in the web container. It is done when the email reaches Shane's inbox, not when the
   event shows up in Sentry.
4. After a week, look at the issue list and quota use, and tune the ignore list and the alert numbers.

To turn it off, remove `SENTRY_DSN` and redeploy.

## Docs

`docs/features/error-tracking.md` with its `docs/manifest.yml` entry, and `SENTRY_DSN` in
`deployment/ENV.md`.

## Left to the builder

How the web server process is detected, where the user ID and site tag are attached, file names, log
wording.
