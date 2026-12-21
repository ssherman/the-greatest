# Disable SendGrid Click Tracking Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every email the app sends carries SendGrid's `X-SMTPAPI` header with click tracking off, so links point directly at our https URLs.

**Architecture:** One class-level `default` header on `ApplicationMailer`, which every mailer inherits. Covered by a test in the existing `ApplicationMailerTest`, plus a note in `docs/features/email.md`.

**Tech Stack:** Rails 8 ActionMailer, Minitest, SendGrid SMTP API (`X-SMTPAPI` header).

**Spec:** `docs/superpowers/specs/2026-12-21-disable-sendgrid-click-tracking-design.md`

## Global Constraints

- The header is exactly `"X-SMTPAPI" => {filters: {clicktrack: {settings: {enable: 0}}}}.to_json`.
- Set via `default` on `ApplicationMailer`, not inside `branded_mail`.
- HSTS (`includeSubDomains`) is untouched.
- Run Rails commands from `web-app/`. Lint is `bundle exec standardrb`.

## Review Focus

- A mailer method that calls `mail` directly instead of `branded_mail`: it still gets the header (pinned by a test in Task 1).
- Every real mailer subclass inherits it, not just the test probe: pinned by the `SystemMailer.smoke_test` assertion in Task 1.
- The value must be JSON SendGrid can parse, not a Ruby hash `inspect`: the test parses it with `JSON.parse`.

---

### Task 1: Default X-SMTPAPI header that disables click tracking

**Files:**
- Modify: `web-app/app/mailers/application_mailer.rb` (add `default` after `layout "mailer"`)
- Test: `web-app/test/mailers/application_mailer_test.rb`
- Modify: `docs/features/email.md` (short subsection under "Delivery per environment")

**Interfaces:**
- Consumes: the existing `ProbeMailer` in the test file; `SystemMailer.smoke_test(domain:, to:)`.
- Produces: nothing later tasks use.

- [ ] **Step 1: Write the failing tests**

Add a `ProbeMailer#direct` method that calls `mail(to: "reader@example.org", subject: "Direct", from: "noreply@example.org") { |f| f.text { render plain: "direct" } }`, with no `branded_mail`. Add a private helper and three tests:

```ruby
test "disables SendGrid click tracking on branded mail" do
  with_env("MAIL_FROM_ADDRESS" => "noreply@example.org") do
    assert_click_tracking_disabled ProbeMailer.probe(domain: :books)
  end
end

test "disables SendGrid click tracking on mail that bypasses branded_mail" do
  assert_click_tracking_disabled ProbeMailer.direct
end

test "disables SendGrid click tracking on a real mailer subclass" do
  with_env("MAIL_FROM_ADDRESS" => "noreply@example.org") do
    assert_click_tracking_disabled SystemMailer.smoke_test(domain: :books, to: "reader@example.org")
  end
end

private

def assert_click_tracking_disabled(mail)
  header = mail.header["X-SMTPAPI"]
  assert header, "expected an X-SMTPAPI header"
  assert_equal 0, JSON.parse(header.value).dig("filters", "clicktrack", "settings", "enable")
end
```

- [ ] **Step 2: Run the tests and check they fail**

Run: `bin/rails test test/mailers/application_mailer_test.rb`
Expected: the three new tests FAIL with "expected an X-SMTPAPI header". The existing tests still pass.

- [ ] **Step 3: Add the default header in `ApplicationMailer`**

`default "X-SMTPAPI" => {filters: {clicktrack: {settings: {enable: 0}}}}.to_json`. Put a comment above it saying why: SendGrid rewrites links to `http://url5480.thegreatestbooks.org`, which has no certificate, and the apex HSTS `includeSubDomains` makes browsers refuse it. Don't turn tracking back on unless that host gets https.

- [ ] **Step 4: Run the tests and check they pass**

Run: `bin/rails test test/mailers/`
Expected: all PASS, no new warning lines.

- [ ] **Step 5: Document it in `docs/features/email.md`**

Add a short "Click tracking is off" subsection under "Delivery per environment". It covers the header, the reason (HSTS + http-only tracking host), and that the SendGrid dashboard setting (Settings → Tracking → Click Tracking) is off too. The header is what keeps it off if the account setting changes.

- [ ] **Step 6: Full suite and lint**

Run: `bin/rails test` and `bundle exec standardrb`
Expected: 0 failures, 0 errors; standardrb clean.

- [ ] **Step 7: Commit**

```bash
git add web-app/app/mailers/application_mailer.rb web-app/test/mailers/application_mailer_test.rb docs/features/email.md
git commit -m "Mail: disable SendGrid click tracking on every message"
```
(with the Co-Authored-By trailer)

No E2E test: this changes no page or flow.
