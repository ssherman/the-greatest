# frozen_string_literal: true

module Api
  # Resolves the bearer token into current_principal, or halts with an RFC 6750
  # response. Unauthenticated failures count against a per-IP window so junk
  # cannot turn into database load; an address already over that window is
  # refused before any lookup. An address inside a connector egress range is the
  # exception: its window is shared by every user of that connector, so refusing
  # before the lookup would let one caller's junk lock all of them out, valid
  # tokens included. There the (indexed) lookup runs first, a good token goes
  # through, and only a failed one is counted and, once the range window is
  # over, answered 429.
  #
  # The mobile app is the other exception. Phones on one mobile network share an
  # address, so a request whose App Check token verified is neither refused by
  # the failure window nor counted on it: a guest, and an app credential that
  # failed, count on the much larger per-address guest window instead. That is
  # only known after the authenticator has run, so an app request over the
  # failure window is refused then, not before. App Check needs no database read.
  # Having no keys to verify App Check with is our outage, not the caller's junk:
  # that is a 503 and counts on no window.
  #
  # Requires VisitorIp, and apply_rate_limit_headers from Api::ErrorRendering.
  module Authentication
    extend ActiveSupport::Concern

    included do
      before_action :authenticate!
    end

    private

    attr_reader :current_principal

    def authenticate!
      shared_window = Services::Api::RateLimiter.connector_range?(visitor_ip)
      unless shared_window
        peek = Services::Api::RateLimiter.peek_unauthenticated(visitor_ip)
        return refuse_over_limit(peek) if peek.exceeded? && !app_check_decides?
      end

      result = Services::Api::Authenticator.call(request)
      return render_authentication_failure(:app_check_unavailable) if result.errors.first == :app_check_unavailable
      return refuse_over_limit(peek) if peek&.exceeded? && !result.app_verified
      return accept_principal(result.data) if result.success?

      # Every other failed-auth outcome -- membership_required included -- counts
      # against a visitor-IP window, so a rejected token can't be replayed for
      # free database load.
      if result.app_verified
        verdict = Services::Api::RateLimiter.hit_ip(:app_guest_address, visitor_ip)
        return refuse_over_limit(verdict) if verdict.exceeded?
      else
        verdict = Services::Api::RateLimiter.hit_unauthenticated(visitor_ip)
        return refuse_over_limit(verdict) if shared_window && verdict.exceeded?
      end
      apply_rate_limit_headers(verdict)
      render_authentication_failure(result.errors.first)
    end

    # Whether the authenticator will ask App Check about this request; says
    # nothing about whether the token is any good. It ignores App Check beside a
    # personal token, so that header must not buy one a database lookup here.
    def app_check_decides?
      Services::Api::Authenticator.app_path?(request.path) &&
        request.headers[Services::Api::AppCheck::HEADER].present? &&
        !Services::Api::Tokens::SECRET_FORMAT.match?(Services::Api::Authenticator.bearer_value(request).to_s)
    end

    # A guest also counts on its address, a ceiling against floods. Its headers
    # are set only when it refuses: otherwise the guest's own window is the one
    # to report, and Api::RateLimited does that.
    def accept_principal(principal)
      if principal.guest?
        verdict = Services::Api::RateLimiter.hit_ip(:app_guest_address, visitor_ip)
        return refuse_over_limit(verdict) if verdict.exceeded?
      end

      @current_principal = principal
      ::ErrorTracking.identify(principal.user.id) if principal.user
    end

    def refuse_over_limit(verdict)
      apply_rate_limit_headers(verdict)
      render_rate_limited(verdict)
    end

    def render_authentication_failure(code)
      case code
      when :membership_required
        render_problem(::Api::Problem.new(
          :membership_required,
          detail: "API access is a membership benefit. Membership covers every site."
        ))
      when :unauthenticated
        render_problem(::Api::Problem.new(:unauthenticated, detail: "Send a personal access token as `Authorization: Bearer <token>`."),
          www_authenticate: bearer_challenge)
      when :app_check_failed
        render_problem(::Api::Problem.new(:app_check_failed, detail: "This request could not be verified as coming from the app."))
      when :app_check_unavailable
        render_problem(::Api::Problem.new(:service_unavailable, detail: "App verification is unavailable right now. Try again shortly."))
      else
        render_problem(::Api::Problem.new(:invalid_token, detail: "The token is malformed, unknown, revoked or expired."),
          www_authenticate: bearer_challenge("invalid_token"))
      end
    end

    # The RFC 6750 `WWW-Authenticate` value for a 401. On a path that is an OAuth
    # resource it also points at the protected-resource metadata (RFC 9728) and
    # names the scope to ask for, which is how a connector discovers where to sign
    # in. Every other path keeps the bare challenge.
    def bearer_challenge(error = nil)
      parts = []
      parts << %(error="#{error}") if error
      resource = ::Oauth::Resources.for_path(request.path)
      if resource
        parts << %(resource_metadata="#{::Api::Host.base_url}#{resource.metadata_path}")
        parts << %(scope="#{resource.scopes(Current.domain).join(" ")}")
      end
      parts.empty? ? "Bearer" : "Bearer #{parts.join(", ")}"
    end
  end
end
