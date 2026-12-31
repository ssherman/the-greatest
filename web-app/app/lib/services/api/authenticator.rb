# frozen_string_literal: true

module Services
  module Api
    # Turns a request's Authorization header into an ::Api::Principal, or a
    # single failure code the controller maps to an RFC 6750 response:
    #
    #   :unauthenticated     no Authorization header at all       -> 401, `Bearer`
    #   :invalid_token       wrong scheme, malformed, unknown, expired -> 401, `Bearer error="invalid_token"`
    #   :membership_required a person with no effective scope and no active membership -> 403, no challenge
    #   :app_check_failed    an app credential without a valid App Check token
    #   :app_check_unavailable no keys to verify an App Check token with, so nobody is let in
    #
    # The only place that knows what a token IS. A session cookie is never
    # consulted: the API is stateless by design.
    #
    # Two kinds of bearer token: a personal access token (`tg_...`, Tokens), tried
    # first because it is recognised by its shape without a database read, and
    # then an OAuth access token a connector was issued through the sign-in flow
    # (Services::Oauth::AccessTokens). An OAuth token only works on the path of the resource its
    # connection was approved for (::Oauth::Resources.for_path), so it is
    # :invalid_token on /api/v1/* and on the other MCP endpoint. An OAuth token whose
    # holder lost their membership is :invalid_token, never :membership_required.
    #
    # The mobile app is the third kind of caller. It sends an App Check token
    # (AppCheck: this is our app) and a bearer that is a guest pass (GuestPasses)
    # or an app token (AppSessions). Both are worthless without the App Check
    # token, and off the app's paths (app_path?) they are unknown bearers like
    # any other. What an app reader may do is fixed: it never depends on the
    # account's membership or role. A personal token is always just that,
    # whatever other headers come with it.
    #
    # One exception: a request dispatched in-process by the MCP server already
    # carries a principal in the Rack env (::Api::DispatchedRequest). It is
    # returned as is, with no second token lookup and no record_use. The MCP
    # dispatcher is the only writer of that key, and it has no HTTP_ prefix, so
    # no client header can set it.
    #
    # NOTE the root anchor on ::Api::Principal -- inside Services::Api a bare
    # `Api::Principal` resolves to Services::Api::Principal and raises.
    class Authenticator
      # app_verified: the request carried an App Check token and it verified,
      # whether or not the bearer beside it was any good.
      Result = Struct.new(:success?, :data, :errors, :app_verified, keyword_init: true)

      def self.call(request) = new(request).call

      # Where app credentials are accepted: /api/v1 except its admin API.
      # Squeezed so that a path the router has not normalised, such as
      # /api/v1//admin, is judged like the one it stands for. As bytes: squeeze
      # raises on invalid UTF-8.
      def self.app_path?(path)
        path = path.b.squeeze("/")
        path.start_with?("/api/v1/") && path != "/api/v1/admin" && !path.start_with?("/api/v1/admin/")
      end

      # The value after the Bearer scheme, or nil when the request has none. As
      # bytes: strip and split raise on invalid UTF-8.
      def self.bearer_value(request)
        scheme, value = request.authorization.to_s.b.strip.split(/\s+/, 2)
        return nil unless scheme&.casecmp?("Bearer")

        value&.strip.presence
      end

      def initialize(request)
        @request = request
      end

      def call
        dispatched = ::Api::DispatchedRequest.principal(@request.env)
        return success(dispatched) if dispatched

        header = @request.authorization
        secret = self.class.bearer_value(@request)
        return authenticate_app(header, secret) if app_request?(secret)

        return failure(:unauthenticated) if header.blank?
        return failure(:invalid_token) if secret.nil?

        personal = Tokens.authenticate(secret)
        return authenticate_personal(personal) if personal

        oauth = ::Services::Oauth::AccessTokens.find_live(secret, resource: ::Oauth::Resources.for_path(@request.path))
        return failure(:invalid_token) if oauth.nil?

        authenticate_oauth(oauth)
      end

      private

      # A personal token is recognised first, so an App Check header beside it
      # is never looked at.
      def app_request?(secret)
        return false if Tokens::SECRET_FORMAT.match?(secret.to_s)
        return false unless self.class.app_path?(@request.path)

        app_check_token.present? || GuestPasses.shape?(secret) || AppSessions.shape?(secret)
      end

      # App Check first: it needs no database read, so a request that is not from
      # our app never reaches the sessions table.
      def authenticate_app(header, secret)
        return failure(:app_check_failed) if app_check_token.blank?

        app_check = AppCheck.verify(app_check_token)
        return refuse_app_check(app_check.errors.first) unless app_check.success?
        return failure(:unauthenticated, app_verified: true) if header.blank?

        principal = app_principal(secret)
        return failure(:invalid_token, app_verified: true) if principal.nil?

        success(principal, app_verified: true)
      end

      def refuse_app_check(reason)
        return failure(:app_check_unavailable) if reason == :keys_unavailable

        Rails.logger.info("event=api_app_check_refused reason=#{reason}")
        failure(:app_check_failed)
      end

      def app_principal(secret)
        if GuestPasses.shape?(secret)
          guest_principal(secret)
        elsif AppSessions.shape?(secret)
          reader_principal(secret)
        end
      end

      # The rate limiter counts a guest on install_id, so there is no guest
      # without one.
      def guest_principal(pass)
        install_id = GuestPasses.verify(pass)
        return if install_id.blank?

        ::Api::Principal.new(user: nil, token: nil, scopes: ::Api::Principal::APP_GUEST_SCOPES, tier: :app_guest, install_id: install_id)
      end

      def reader_principal(secret)
        session = AppSessions.authenticate(secret)
        return if session.nil?

        AppSessions.record_use(session)
        ::Api::Principal.new(user: session.user, token: session, scopes: ::Api::Principal::APP_READER_SCOPES, tier: :app)
      end

      def app_check_token = @request.headers[AppCheck::HEADER]

      def authenticate_personal(token)
        user = token.user
        scopes = ::Api::Scopes.effective(token.scopes, user)
        return failure(:membership_required) if user.person? && scopes.empty? && !user.member?

        Tokens.record_use(token)
        success(::Api::Principal.new(user: user, token: token, scopes: scopes, tier: tier_for(user, scopes)))
      end

      # A connector's access token carries what the member approved, cut down to
      # what the member may hold today, like a personal token. Unlike a personal
      # token there is no 403 for a lapsed member: the person at the other end is
      # an agent that cannot act on "membership_required", so it gets the 401 that
      # sends it back through sign-in, where the member sees the real reason (D12).
      def authenticate_oauth(token)
        user = token.connection.user
        scopes = ::Oauth::Resources.usable_scopes(token.connection, Current.domain)
        return failure(:invalid_token) if scopes.empty?

        ::Services::Oauth::AccessTokens.record_use(token)
        success(::Api::Principal.new(user: user, token: token, scopes: scopes, tier: tier_for(user, scopes)))
      end

      def tier_for(user, scopes)
        return :system if user.service?

        (scopes.any? { |scope| ::Api::Scopes.admin?(scope) }) ? :admin : :member
      end

      def success(principal, app_verified: false)
        Result.new(success?: true, data: principal, errors: [], app_verified: app_verified)
      end

      def failure(code, app_verified: false)
        Result.new(success?: false, data: nil, errors: [code], app_verified: app_verified)
      end
    end
  end
end
