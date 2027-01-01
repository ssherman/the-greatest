# frozen_string_literal: true

# Tunables for the public API. Rails config, not an admin UI: changing a limit
# is a reviewed deploy, and there is exactly one place to read to know the
# whole answer. Spec: docs/superpowers/specs/2026-09-12-public-api-framework-design.md §4.
#
# Limits are keyed on the ACCOUNT, never the token, so minting more tokens
# never multiplies quota. The system tier is finite on purpose: it protects
# Postgres from a runaway agent loop, not from us.
#
# The mobile app has two tiers on their own counters: app is a signed-in reader,
# per account; app_guest is a signed-out install, per install. Both are sized so
# that a person browsing never reaches them.
# Spec: docs/superpowers/specs/2026-12-29-mobile-app-api-access-design.md
Rails.application.configure do
  config.x.api.rate_limits = {
    member: {per_minute: 60, per_day: 5_000},
    system: {per_minute: 600, per_day: 200_000},
    admin: {per_minute: 600, per_day: 200_000},
    app: {per_minute: 300, per_day: 30_000},
    app_guest: {per_minute: 300, per_day: 20_000}
  }

  # 401 responses per visitor IP per minute. Bounds database load from junk;
  # the defence against guessing is the token's 238 bits of entropy, not this.
  config.x.api.unauthenticated_per_minute = 60

  config.x.api.max_tokens_per_user = 10

  # OAuth endpoints, per visitor IP per minute. Dynamic client registration is
  # rare (a client registers once), so its limit is the tightest.
  # Spec: docs/superpowers/specs/2026-11-02-mcp-oauth-design.md D13.
  config.x.api.oauth_register_per_minute = 10
  config.x.api.oauth_token_per_minute = 30

  # How long an admin connection may keep refreshing after the admin approved
  # it. Past this the refresh is invalid_grant (the connection is not revoked)
  # and the admin approves again. Member connections have no such limit.
  # Spec: docs/superpowers/specs/2026-11-02-mcp-oauth-design.md D5.
  config.x.api.oauth_admin_approval_lifetime = 30.days

  # Where an approval for the admin endpoint may send the admin back to. A
  # loopback redirect (a client on the admin's own machine, such as Claude Code
  # or Codex) is always accepted; any other redirect needs its host here, and is
  # then accepted over https on the default port only. Checked when the admin
  # approves, never on a refresh, so taking a host off leaves its existing
  # connections working until they next need approval. The member endpoint
  # accepts any registered redirect. Lowercase host names, exact match.
  config.x.api.oauth_admin_redirect_hosts = []

  # A dynamically registered client that nobody approved within this long is
  # deleted by Oauth::PruneJob (spec D6: "no grant after 30 days").
  config.x.api.oauth_unused_client_lifetime = 30.days

  # How long a used or expired authorization code row is kept. Doorkeeper codes
  # live 10 minutes, so a day is far more than any check needs.
  config.x.api.oauth_grant_retention = 1.day

  # Egress ranges of hosted MCP connectors. Thousands of users reach us from
  # these few addresses, so a per-IP limit would throttle one user's neighbours.
  # An address inside a range shares one counter named for the range, with the
  # budget in connector_range_per_minute below, instead of a per-IP window.
  # Published by the vendor, not secrets. Sources:
  #   https://claude.com/docs/connectors/building/authentication.md (connector egress, 160.79.104.0/21)
  #   https://platform.claude.com/docs/en/api/ip-addresses (153.61.208.0/20)
  # Adding another vendor is one entry here.
  config.x.api.connector_egress_ranges = {
    anthropic: %w[160.79.104.0/21 153.61.208.0/20]
  }

  # Per-minute budget for each range above, keyed by window (the pre-auth 401
  # window, dynamic client registration, the token endpoint). A window left out
  # here counts per address even inside a range; the mobile app's are.
  config.x.api.connector_range_per_minute = {
    unauthenticated: 3_000,
    oauth_register: 600,
    oauth_token: 3_000
  }

  # Book changes one member may make through the API per UTC day (library API).
  # Counted per change, not per request, so a batch of 50 costs 50.
  config.x.api.library_changes_per_day = 1_000

  # Most items one batch request may carry.
  config.x.api.library_batch_max = 50

  # Most custom lists a member may own before the API refuses to create another.
  config.x.api.max_custom_lists = 500

  # Most list ids one ranking request may carry (exclude_list_ids, list_ids).
  config.x.api.ranking_lists_batch_max = 1000

  # The mobile app proves it is our app with a Firebase App Check token
  # (Services::Api::AppCheck). The project number and the app ids are public
  # identifiers, not secrets: every copy of the app carries them.
  # app_check_apps maps a Firebase app id to "ios" or "android". With it empty,
  # or the project number blank, every App Check token is refused.
  # The iOS app is bundle id org.thegreatestbooks.www in the the-greatest-books
  # Firebase project, registered 2026-12-31.
  # Spec: docs/superpowers/specs/2026-12-29-mobile-app-api-access-design.md
  config.x.api.app_check_project_number = "735268360576"
  config.x.api.app_check_apps = {
    "1:735268360576:ios:49519d8a2474807c5bf165" => "ios"
  }

  # Off in development only, so the API can be called with curl: any non-blank
  # X-Firebase-AppCheck value is then accepted.
  config.x.api.app_check_enforced = !Rails.env.development?

  # The mobile app, per visitor IP per minute. A mobile network puts thousands of
  # phones behind one address, so these are protection against floods, not the
  # working limits (those are the app tiers above): guest requests, new guest
  # passes, sign-ins, and sign-in hints. A guest request counts here only while
  # its install is within its own tier. The pass limit is high because nothing
  # identifies an install before it has a pass, so one phone retrying in a loop
  # would otherwise shut out every new install behind its address; a lower one
  # would protect nothing, as 20 passes at 300 a minute already reach the ceiling
  # on guest requests.
  config.x.api.app_guest_address_per_minute = 6_000
  config.x.api.app_guest_pass_per_minute = 600
  config.x.api.app_session_per_minute = 30
  config.x.api.app_sign_in_hint_per_minute = 20
end
