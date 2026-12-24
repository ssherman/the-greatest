# Sentry Exceptions Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Email Shane when a page or API request fails with an unhandled exception, without using up the Sentry quota or slowing the site.

**Architecture:** One module, `ErrorTracking`, owns every contact with Sentry: it starts the SDK in the web process only, scrubs and caps reports in `before_send`, and is what app code calls. `sentry-rails` middleware captures unhandled request exceptions; a few places that turn an exception into a friendly failure call `ErrorTracking.report`.

**Tech Stack:** Rails 8.1, Ruby 4.0, `sentry-ruby` / `sentry-rails` 7.3, Minitest + Mocha.

**Spec:** `docs/superpowers/specs/2026-12-22-sentry-exceptions-design.md`

## Global Constraints

- Gems: `sentry-ruby` and `sentry-rails`, `~> 7.3`. Not `sentry-sidekiq`.
- Sentry runs only when `SENTRY_DSN` is set **and** the process is the web server. A missing or malformed DSN never stops the app from booting. Never log or commit a DSN value.
- Never sent: email, IP address, cookies, query string, request body, database values, local variables, referrer.
- Per web process per hour: 30 of the same error, 200 of all errors.
- No tracing, session tracking, logs, metrics or profiling. No Sentry headers on outgoing calls.
- No test sends anything over the network.
- Do not run `bin/rails generate sentry` or copy Sentry's setup snippet: it turns on IPs and request bodies.
- Run Rails commands from `web-app/`. Lint with `bundle exec standardrb`. Do not run brakeman.
- Inside `Services::`, `Mcp::` and `Api::`, write `::ErrorTracking`.

## Review Focus

- A database error wrapped in `ActionView::Template::Error` copies the row values into the wrapper's message: every message in the chain is cut to its first line (Task 1).
- An exception message that is nil, empty or not valid UTF-8: the report still goes out and nothing raises (Task 1).
- `SENTRY_DSN` present but blank or garbage: the app boots, logs one warning without the value, and sends nothing (Task 2).
- Sentry down or refusing events: the visitor gets the same response as without Sentry (Task 2).
- Mail queued from a web request: the job payload carries no Sentry data (Task 2).

## Files

| File | Responsibility |
|---|---|
| `web-app/lib/error_tracking.rb` | Start, settings, `report`, `identify`, `tag_site` |
| `web-app/lib/error_tracking/scrubber.rb` | Masks exception messages |
| `web-app/lib/error_tracking/flood_cap.rb` | Hourly per-process counters |
| `web-app/config/initializers/sentry.rb` | Requires and starts it |
| `web-app/lib/tasks/sentry.rake` | `sentry:smoke` |
| `web-app/test/support/error_tracking_helper.rb` | Starts Sentry with an in-memory transport for a test |

The module lives in `lib/`, outside the autoloader, because an initializer cannot use a reloadable constant.
Add `error_tracking` and `error_tracking.rb` to the `ignore:` list of `config.autoload_lib` in
`config/application.rb`, with a comment saying so.

---

### Task 1: Scrubber and flood cap

**Files:**
- Create: `web-app/lib/error_tracking/scrubber.rb`, `web-app/lib/error_tracking/flood_cap.rb`
- Modify: `web-app/config/application.rb` (the `autoload_lib` ignore list)
- Test: `web-app/test/lib/error_tracking/scrubber_test.rb`, `web-app/test/lib/error_tracking/flood_cap_test.rb`

**Interfaces:**
- Produces: `ErrorTracking::Scrubber.scrub(messages, database:) -> Array<String>` where `messages` is an array of strings or nils and `database` is a boolean
- Produces: `ErrorTracking::FloodCap.new(clock: -> { Time.now })`, `#allow?(key) -> Boolean`, constants `SAME_ERROR_PER_HOUR = 30`, `ALL_ERRORS_PER_HOUR = 200`

- [ ] **Step 1: Write the failing scrubber tests**

```ruby
test "masks email addresses" do
  assert_equal ["No such customer: [email]"], scrub(["No such customer: jane.doe+x@example.co.uk"])
end

test "keeps every line of an ordinary message" do
  assert_equal ["one\ntwo"], scrub(["one\ntwo"])
end

test "keeps only the first line of every message when the chain has a database error" do
  detail = "PG::UniqueViolation: ERROR:  duplicate key\nDETAIL:  Key (name)=(Jane) already exists."
  assert_equal ["PG::UniqueViolation: ERROR:  duplicate key"] * 2, scrub([detail, detail], database: true)
end

test "survives nil, empty and invalid UTF-8 messages" do
  result = scrub([nil, "", "bad \xFF byte a@b.org"])
  assert_equal ["", ""], result.first(2)
  assert result.last.valid_encoding?
  assert_includes result.last, "[email]"
end
```

`scrub(messages, database: false)` is a private helper in the test calling `ErrorTracking::Scrubber.scrub`.

- [ ] **Step 2: Write the failing flood cap tests**, each with a clock lambda reading a local `now`

```ruby
test "allows 30 of the same error an hour" do
  assert_equal 30, 40.times.count { cap.allow?("a") }
end

test "a different error still goes through" do
  40.times { cap.allow?("a") }
  assert cap.allow?("b")
end

test "allows 200 errors an hour in total" do
  assert_equal 200, 300.times.count { |i| cap.allow?("error-#{i}") }
end

test "refused copies do not use up the total" do
  500.times { cap.allow?("a") }
  assert_equal 170, 300.times.count { |i| cap.allow?("error-#{i}") }
end

test "a new hour resets both counts" do
  300.times { |i| cap.allow?("error-#{i % 10}") }
  now += 1.hour
  assert cap.allow?("error-1")
end
```

- [ ] **Step 3: Run them.** `bin/rails test test/lib/error_tracking` Expected: errors, uninitialized constant.
- [ ] **Step 4: Implement both classes.** Tests require the files with `require Rails.root.join("lib/error_tracking/...")` until Task 2 adds the initializer. `FloodCap` guards its counters with a `Mutex`; the hour starts at the first event after a reset. `Scrubber` calls `scrub` on the string first, to drop invalid bytes.
- [ ] **Step 5: Run them again.** Expected: PASS. Then `CI=1 bin/rails zeitwerk:check` Expected: "All is good!"
- [ ] **Step 6: Commit.** `Error tracking: scrub messages and cap floods`

---

### Task 2: Start Sentry in the web process and capture request errors

**Files:**
- Modify: `web-app/Gemfile`, `web-app/Gemfile.lock`
- Create: `web-app/lib/error_tracking.rb`, `web-app/config/initializers/sentry.rb`, `web-app/test/support/error_tracking_helper.rb`
- Modify: `web-app/app/controllers/concerns/session_authentication.rb` (`find_current_session`), `web-app/app/controllers/concerns/api/authentication.rb` (`authenticate!`, on success), `web-app/app/controllers/concerns/current_domain.rb` (`set_current_domain`), `web-app/test/test_helper.rb`
- Test: `web-app/test/lib/error_tracking_test.rb`, `web-app/test/integration/error_tracking_test.rb`

**Interfaces:**
- Consumes: Task 1's `Scrubber.scrub` and `FloodCap#allow?`
- Produces: `ErrorTracking.start(dsn: ENV["SENTRY_DSN"], web_server: ErrorTracking.web_server?) { |config| } -> Boolean`; the block runs last, so callers can override settings
- Produces: `ErrorTracking.report(error) -> nil`, never raises, does nothing when not started
- Produces: `ErrorTracking.identify(user_id) -> nil`, `ErrorTracking.tag_site(domain) -> nil`
- Produces, for tests: `with_error_tracking { }` starts with `Sentry::DummyTransport` and no background thread, and always calls `Sentry.close`; `sentry_reports -> Array<Hash>` returns the sent events as string-keyed hashes

**Settings `start` applies.** Set all of them explicitly, even where 7.3 defaults to the same value, because 8.0 changes the privacy ones:

| Setting | Value |
|---|---|
| `traces_sample_rate`, `traces_sampler` | `nil` |
| `auto_session_tracking`, `propagate_traces` | `false` |
| `trace_propagation_targets`, `breadcrumbs_logger` | `[]` |
| `enabled_patches` | `[:puma]` |
| `background_worker_threads` | `1` (queue stays at the default 30) |
| `rails.register_error_subscriber`, `rails.structured_logging.enabled` | `false` |
| `rails.skippable_job_adapters` | `["ActiveJob::QueueAdapters::SidekiqAdapter"]` |
| `data_collection.user_info`, `.cookies`, `.url_query_params`, `.stack_frame_variables`, `.database_query_data`, `.queues` | `false` |
| `data_collection.graphql.document`, `.graphql.variables` | `false` |
| `data_collection.http_bodies` | `[]` |
| `data_collection.http_headers.request` | mode `:allow_list`, terms `user-agent content-type accept x-request-id` |
| `data_collection.http_headers.response` | `false` |
| `before_send` | below |

Do not also assign `send_default_pii`: it replaces the whole `data_collection` object. Leave `excluded_exceptions` alone.

`before_send`, in this order: build the flood key from the last exception's `type` plus the `filename` and `lineno` of its last `in_app` frame (just the type when there is none); return nil if the cap refuses; scrub every `event.exception.values[].value`, passing `database: true` when any exception in the chain is an `ActiveRecord::StatementInvalid` or a `PG::Error`. If this callback raises, Sentry drops the event, which is what we want.

- [ ] **Step 1: Add the gems** next to `faraday` with a one-line comment, then `bundle install`. Expected: 7.3.x of both in the lockfile and no other gem upgraded.
- [ ] **Step 2: Write the failing unit tests** in `test/lib/error_tracking_test.rb`

```ruby
test "does not start without a DSN, or with a blank one" do
  refute ErrorTracking.start(dsn: nil, web_server: true)
  refute ErrorTracking.start(dsn: "  ", web_server: true)
  refute Sentry.initialized?
end

test "a malformed DSN logs a warning without the value and does not raise" do
  ["not a dsn", "foo"].each do |bad|
    Rails.logger.expects(:warn).with { |line| line.include?("SENTRY_DSN") && !line.include?(bad) }
    refute ErrorTracking.start(dsn: bad, web_server: true)
  end
  refute Sentry.initialized?
end

test "does not start outside the web server" do
  refute ErrorTracking.start(dsn: Sentry::TestHelper::DUMMY_DSN, web_server: false)
  refute Sentry.initialized?
end

test "report does nothing when not started and never raises when Sentry fails"
  # not started: assert_nil ErrorTracking.report(RuntimeError.new("x"))
  # started: Sentry.stubs(:capture_exception).raises("down"); assert_nil ErrorTracking.report(...)

test "the 31st copy of an error is not sent"
  # 31 reports raised from one line of app code -> 30 sentry_reports

test "email addresses and database detail lines are gone from every exception in the chain"
  # raise ActiveRecord::StatementInvalid with a DETAIL line, rescue it, raise a second error with
  # the same message; the JSON of sentry_reports has neither "DETAIL" nor the address
```

- [ ] **Step 3: Write the failing request tests** in `test/integration/error_tracking_test.rb`, using a real public page on the books host and a stubbed action that raises `RuntimeError, "boom"`

```ruby
test "an unhandled error is reported once, with the site, the user and the request id"
  # signed in as users(:regular_user), on a page that loads current_user
  # one report; tags["site"] == "books"; user == {"id" => id}; tags["request_id"] present

test "an API error carries the token's user id"
test "an anonymous error carries no user"
test "a 404 is not reported"
test "a successful request sends nothing at all"
  # assert_empty on the transport's envelopes, not only its events

test "nothing private is in the report"
  # POST with ?q=secret-query, a body value "secret-body", a cookie "secret-cookie", referrer
  # "https://x.test/?q=secret-referrer", CF-Connecting-IP and X-Forwarded-For 203.0.113.77
  # refute_includes report JSON for each of those five values and the user's email

test "a transport failure does not change what the visitor gets"
  # DummyTransport#send_envelope stubbed to raise; the same RuntimeError "boom" surfaces

test "mail queued from a request carries no Sentry data"
  # inside with_error_tracking, a MailDeliveryJob's #serialize has no "_sentry" key
```

`show_exceptions` is `:rescuable` in test, so an unhandled error surfaces through `assert_raises`.

- [ ] **Step 4: Run both files.** Expected: FAIL, `ErrorTracking.start` undefined.
- [ ] **Step 5: Implement.** `web_server?` is `defined?(::Rails::Server)` as a boolean: true under `bin/rails server`, which is what the container runs, and false in Sidekiq, rake, runner and the console. `start` logs `Error tracking started` at info. The initializer is the `require` plus `ErrorTracking.start`. Call `identify` only where a user has already been loaded; it must not cause a query.
- [ ] **Step 6: Run both files.** Expected: PASS.
- [ ] **Step 7: Check real processes.** With `SENTRY_DSN=http://key@127.0.0.1:9/1`, start `bin/rails server -p 3999`, confirm the log line, and stop it by its process ID. Run `bin/rails runner 'puts Sentry.initialized?'` with the same variable. Expected: `false`. Then the same runner command with `WEB_CONCURRENCY` unset and no DSN. Expected: `false`, no warning.
- [ ] **Step 8: Commit.** `Report unhandled request errors to Sentry`

---

### Task 3: Report the failures that code catches

**Files:**
- Modify: `web-app/app/controllers/auth_controller.rb` (`sign_in`'s `rescue => e`), `web-app/app/lib/services/authentication_service.rb`, `web-app/app/lib/services/billing/{ensure_customer,create_checkout_session,create_portal_session}.rb`, `web-app/app/lib/mcp/dispatcher.rb` (`dispatch`)
- Test: the existing test file of each

**Interfaces:**
- Consumes: `ErrorTracking.report(error)`

- [ ] **Step 1: Write the failing tests.** In each file, add `ErrorTracking.expects(:report).with(instance_of(...)).once` to a copy of the existing failure test and keep its assertions on the response:

| Test file | Failure | Class |
|---|---|---|
| `auth_controller_test.rb` | `AuthenticationService.call` raises | `RuntimeError` |
| `authentication_service_test.rb` | unexpected error; user save failure; account lookup failure; token minting failure | the raised class |
| `ensure_customer_test.rb`, `create_checkout_session_test.rb`, `create_portal_session_test.rb` | Stripe failure | `::Stripe::APIConnectionError` |
| `dispatcher_test.rb` | controller raises | `RuntimeError` |

Also in `authentication_service_test.rb`, `ErrorTracking.expects(:report).never` for: an invalid token, an unsupported provider, an unverified-email conflict, an ambiguous account.

- [ ] **Step 2: Run the six files.** Expected: the new tests FAIL, "expected exactly once, invoked never".
- [ ] **Step 3: Add one `::ErrorTracking.report(e)` line** to each rescue in the table. In `AuthenticationService` that is the lookup, `RecordInvalid` and catch-all clauses. Change nothing else. The dispatcher keeps its `Rails.error.report` call.
- [ ] **Step 4: Run the six files.** Expected: PASS.
- [ ] **Step 5: Commit.** `Report sign-in, checkout and MCP failures that code catches`

---

### Task 4: Release, smoke task and docs

**Files:**
- Create: `web-app/lib/tasks/sentry.rake`, `docs/features/error-tracking.md`
- Modify: `web-app/Dockerfile`, `.github/workflows/build-web-image.yml`, `deployment/ENV.md`, `docs/manifest.yml`
- Test: `web-app/test/lib/tasks/sentry_rake_test.rb`

**Interfaces:**
- Consumes: `ErrorTracking.start(dsn:, web_server:) { |config| }`

- [ ] **Step 1: Write the failing rake tests**, following `test/lib/tasks/worldcat_rake_test.rb` for loading the file

```ruby
test "aborts when SENTRY_DSN is missing or unusable"
  # SystemExit, message names SENTRY_DSN, for nil and for "foo"

test "sends one test error and prints its id"
  # started with DummyTransport; one report of type ErrorTracking::SmokeTest; output has its event_id
```

- [ ] **Step 2: Run it.** Expected: FAIL, no such task.
- [ ] **Step 3: Implement `sentry:smoke`.** It starts with `web_server: true` and `background_worker_threads = 0`, so the send finishes before the task exits, then captures an `ErrorTracking::SmokeTest` whose message holds the current time. If no event ID comes back it aborts. It says the check is finished only when the email arrives.
- [ ] **Step 4: Run it.** Expected: PASS.
- [ ] **Step 5: Set the release.** In the Dockerfile's final stage, just before `ENTRYPOINT`: `ARG GIT_SHA` then `ENV SENTRY_RELEASE=$GIT_SHA`. In the "Build and push Docker image" step: `build-args: GIT_SHA=${{ github.sha }}`. The SDK reads `SENTRY_RELEASE` by itself.
- [ ] **Step 6: Write the docs.** `error-tracking.md`: what is and is not reported, what a report holds, the cap and why Sentry's counts run low in a flood, how to report a caught error, the two alerts, `sentry:smoke`, how to turn it off, and that starting the app with anything other than `bin/rails server` turns it off. Add its `docs/manifest.yml` entry (`domains: [shared]`, `kind: feature`) and a `SENTRY_DSN` section in `ENV.md` with a placeholder value.
- [ ] **Step 7: Run** `bin/rails test test/lint/docs_manifest_test.rb`. Expected: PASS.
- [ ] **Step 8: Commit.** `Sentry: release, smoke task and docs`

---

### Task 5: Measure, set up the alerts, prove the email

Nothing here is a code change, except fixes for what it finds.

- [ ] **Step 1: Measure.** In a throwaway integration test (not committed), run with `CI=1` so the app is eager loaded: warm up, then alternate blocks of 100 requests with Sentry off and on until each has 1,000, for one public page and one signed-in page. Record both medians in the PR description. If either grows by more than 1 ms, stop and bring the numbers to Shane.
- [ ] **Step 2: Run everything.** `bin/rails test` Expected: 0 failures and no new warning lines. `bundle exec standardrb` Expected: no offenses.
- [ ] **Step 3: Change the default alert** (Sentry MCP, `update_alert_rule` on `6561386`): keep its triggers; the email action's target becomes user `3006884`.
- [ ] **Step 4: Create the second alert** (`create_alert_rule`, project `the-greatest`), named "One error more than 50 times in an hour": trigger `every_event`, filter `event_frequency_count` with interval `1h` and value `50`, email to user `3006884`, `frequencyMinutes` 1440. Read both back with `get_alert_rule`.
- [ ] **Step 5: Send a real test event** from this machine with `SENTRY_DSN` set only for that command: `bin/rails sentry:smoke`. Confirm it in Sentry with `search_errors`, check it holds no IP or email, and ask Shane whether the email arrived. If the event is missing, check `find_dropped_events` for a quota reason.
- [ ] **Step 6: Resolve the test issue** in Sentry once Shane has the email.

**Before the merge, Shane:** `SENTRY_DSN` in `secrets/.env.production`; notification settings and the other project settings in the spec.
**After the merge:** run `bin/rails sentry:smoke` in the web container. A week later, review the issue list and quota.
