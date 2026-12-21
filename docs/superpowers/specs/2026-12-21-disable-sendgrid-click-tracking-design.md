# Disable SendGrid click tracking

## Why

Every link in our outbound email is broken. SendGrid's click tracking rewrites each link to
`http://url5480.thegreatestbooks.org/ls/click?upn=...`. That hostname serves plain http only;
SendGrid never got a certificate for it. Since the books launch on the apex (2026-12-21),
`thegreatestbooks.org` sends `Strict-Transport-Security: max-age=31536000; includeSubDomains`
(from nginx `ssl-params.conf` and Rails `force_ssl`). A browser that has visited the site then
upgrades the tracking link to https, finds no matching certificate, and blocks the page with no
way past it. The redirect itself works (curl gets a 302 to the real page).

This hits every mailer: admin notifications, membership mail and Goodreads import mail, for
every recipient who has visited the books site. Shane doesn't use click tracking.

## Goal

Links in our email point directly at our own https URLs.

Non-goals: fixing links in emails already sent (they stay broken; the destination is reachable
by going to the site directly). Changing HSTS: `includeSubDomains` stays.

## Approaches

1. **Turn click tracking off (chosen).** Set SendGrid's `X-SMTPAPI` header on every message to
   disable the `clicktrack` filter, and switch it off in the SendGrid dashboard too. No DNS or
   Cloudflare work. The only loss is click stats, which nobody uses.
2. **https click tracking.** Proxy `url5480` through Cloudflare and ask SendGrid support to
   enable SSL click tracking. Keeps the stats and fixes already-sent links, but it needs cfrules
   changes and a support ticket. Not worth it for stats nobody reads.
3. **Drop `includeSubDomains`.** Ruled out: browsers keep the header they already cached for a
   year, and it weakens HSTS.

## Design

- `ApplicationMailer` declares a `default` header:
  `"X-SMTPAPI" => {filters: {clicktrack: {settings: {enable: 0}}}}.to_json`. A class-level
  `default` applies to every message from every subclass, whether or not it goes through
  `branded_mail`, so a new mailer can't miss it. A comment there says why (the HSTS breakage
  above), so nobody turns tracking back on to get click stats.
- Test in `application_mailer_test.rb`: a message from a real subclass carries the header, and it
  parses to `enable: 0`.
- `docs/features/email.md` gets a short note that click tracking is off on purpose, and why.
- **Shane, by hand:** SendGrid dashboard → Settings → Tracking → Click Tracking → off. This takes
  effect immediately, before the deploy, and covers mail sent from anywhere else on the account.
  The header keeps the fix in the repo even if the account setting changes later.

Left to the builder: exactly where the test goes and which subclass it uses.

## Side finding (not in this change)

The apex has two SPF TXT records (`include:zoho.com` and `include:_spf.firebasemail.com`). Two
`v=spf1` records is an SPF permerror. They should be merged into one. That's a DNS change, so it
goes outside this repo.
