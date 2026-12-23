# Error tracking

Sentry emails Shane when a page or API request fails with an exception nobody handled. One module,
`ErrorTracking` (`web-app/lib/error_tracking.rb`), is the app's only contact with it. Design and the
reasons behind it: `docs/superpowers/specs/2026-12-22-sentry-exceptions-design.md`.

## What is reported

- Any exception that turns a page or API request into a server error. `sentry-rails` catches these by
  itself.
- A few failures that code catches and turns into a friendly message: unexpected sign-in errors,
  Stripe failures at checkout and on the billing page, and an MCP tool that fails unexpectedly.

Not reported: 404s, bad requests, expired CSRF tokens and rate limits (the gem's default ignore list);
expected sign-in refusals; background jobs, rake tasks, `rails runner` and the console; browser
JavaScript.

There are many other places that catch an error and carry on. Sentry does not see those. To report one,
add a line to its `rescue`:

```ruby
rescue ::Stripe::StripeError => e
  ::ErrorTracking.report(e)
```

`report` never raises, and does nothing where Sentry is not running. Do it only where a visitor hits the
failure and somebody should fix it.

## What a report holds

The exception, its backtrace with a few lines of source, the path without its query string, the request ID
(search the container log for it), the site as a tag, the user's ID when the request had already loaded
the user, the browser's user agent, and the git commit of the running image.

It holds no email address, IP address, cookie, query string, form or JSON body, local variable or
referrer. `ErrorTracking.restrict_data` sets each of these explicitly, because version 8 of the gem turns
most of them on. `ErrorTracking::Scrubber` masks email addresses in exception messages and cuts database
errors to their first line. A message can still quote some other value.

## The flood cap

Each web process sends at most 30 of the same error and 200 errors in all per hour
(`ErrorTracking::FloodCap`). "The same" means the same class raised from the same line of our code. This
keeps an outage from using up the month's quota. **During a flood Sentry's counts are too low;** the
container log has every error. The counters are in memory and reset on a deploy.

## Where it runs

Only in a process started with `bin/rails server`, and only when `SENTRY_DSN` is set
(`deployment/ENV.md`). Starting the app any other way, such as running `puma` directly, turns error
tracking off without a warning. The boot log says `Error tracking started` when it is on.

Reports go out on a background thread with a queue of 30, so a request never waits for Sentry. Tracing,
session tracking, logs and metrics are off, so a request that succeeds sends nothing.

## Alerts

Both email Shane by name, in the Sentry project `the-greatest`:

- **Send a notification for high priority issues:** a new error, one that comes back after being
  resolved, or one that escalates.
- **One error more than 50 times in an hour:** at most once a day for each error.

Mark an issue as resolved in Sentry once it is fixed. That is what makes its return send an email.

## Checking that it works

```bash
bin/rails sentry:smoke
```

It sends one test error with the same settings and prints its ID, or says why it could not, including
when the account is over its quota. Every run is a new issue, so every run should send an email. It has
passed when the email arrives. Resolve the test issue afterwards.

## Turning it off

Remove `SENTRY_DSN` from `secrets/.env.production` and deploy.
