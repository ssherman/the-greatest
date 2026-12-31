# frozen_string_literal: true

# RFC 9457 Problem Details, one per error code the API can answer with. The
# `code` member is the stable machine-readable string clients switch on. For a
# public code, `type` points at that code's section on this host's /developers
# page (which ships in increment 3 -- a type URI is an identifier first and a
# link second).
#
# 500s are deliberately not here: an unexpected exception is a bug, and the
# base controller lets it reach Rails' handler (a generic JSON 500) rather than
# dressing it up.
module Api
  class Problem
    CONTENT_TYPE = "application/problem+json"

    DEFINITIONS = {
      unauthenticated: [401, "Authentication required"],
      invalid_token: [401, "Invalid token"],
      membership_required: [403, "Membership required"],
      insufficient_scope: [403, "Insufficient scope"],
      forbidden: [403, "Forbidden"],
      not_found: [404, "Not found"],
      invalid_parameter: [400, "Invalid parameter"],
      conflict: [409, "Conflict"],
      unprocessable: [422, "Unprocessable"],
      rate_limited: [429, "Rate limit exceeded"],
      search_unavailable: [503, "Search unavailable"],
      bad_gateway: [502, "Bad gateway"],
      service_unavailable: [503, "Service unavailable"]
    }.freeze

    CODES = DEFINITIONS.keys.freeze

    # Codes only the mobile app is ever sent. They are a separate hash because
    # /developers prints a row for every entry in DEFINITIONS; these are
    # documented in the app's own OpenAPI document, so `type` points there.
    APP_DEFINITIONS = {
      app_check_failed: [401, "App verification failed"],
      sign_in_required: [401, "Sign in required"],
      invalid_firebase_token: [401, "Invalid sign-in token"],
      email_verification_required: [403, "Email verification required"],
      ambiguous_account: [409, "Ambiguous account"],
      unsupported_provider: [422, "Unsupported sign-in method"],
      account_lookup_failed: [503, "Account lookup failed"],
      user_creation_failed: [503, "Account creation failed"],
      authentication_failed: [503, "Sign-in failed"]
    }.freeze

    APP_CODES = APP_DEFINITIONS.keys.freeze

    attr_reader :code, :status, :title, :detail

    def initialize(code, detail: nil)
      @code = code.to_sym
      @status, @title = DEFINITIONS.fetch(@code) { APP_DEFINITIONS.fetch(@code) }
      @detail = detail
    end

    def to_h
      {
        type: type,
        title: title,
        status: status,
        code: code.to_s,
        detail: detail
      }.compact
    end

    private

    def type
      return "#{Host.base_url}/api/v1/app/openapi.json" if APP_DEFINITIONS.key?(code)

      "#{Host.base_url}/developers#errors-#{code}"
    end
  end
end
