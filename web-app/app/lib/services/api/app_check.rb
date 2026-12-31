# frozen_string_literal: true

require "jwt"
require "faraday"
require "json"
require "monitor"

module Services
  module Api
    # Verifies a Firebase App Check token: Google's signed statement that a
    # request comes from our own mobile app. It names the app, never the person
    # or the phone. The checks are the ones Firebase lists for a backend without
    # its Admin SDK: https://firebase.google.com/docs/app-check/custom-resource-backend
    #
    # Never fails open: with no app configured, or no keys to check against,
    # the token is refused.
    class AppCheck
      Result = Struct.new(:success?, :data, :errors, keyword_init: true)

      HEADER = "X-Firebase-AppCheck"
      JWKS_URL = "https://firebaseappcheck.googleapis.com/v1/jwks"
      ISSUER_PREFIX = "https://firebaseappcheck.googleapis.com/"
      ALGORITHM = "RS256"
      TYPE = "JWT"

      # Firebase's documented maximum. Keys older than this are not used, even
      # when Google cannot be reached for new ones.
      KEY_TTL = 6.hours

      # New keys are asked for from this age on, while the held ones can still be
      # used: a fetch that fails then refuses nobody, and there is an hour to try
      # again in. Requests in this process still wait on the lock while that
      # fetch times out.
      KEY_REFRESH_AFTER = 5.hours
      UNKNOWN_KID_REFETCH_COOLDOWN = 30.seconds
      KEY_CACHE_LOCK = Monitor.new

      # What verify reports in development, where no real token is needed.
      UNENFORCED = {app_id: "app-check-not-enforced", client: "ios"}.freeze

      class KeysUnavailable < StandardError; end

      # data is {app_id:, client:}. errors is one of [:not_configured],
      # [:malformed], [:bad_signature], [:expired], [:wrong_issuer],
      # [:wrong_audience], [:wrong_app], [:keys_unavailable].
      def self.verify(token)
        return failure(:malformed) unless token.is_a?(String) && token.valid_encoding? && token.present?

        config = Rails.application.config.x.api
        # Only an explicit false: a setting that went missing must not open the door.
        return success(UNENFORCED) if config.app_check_enforced == false

        project_number = config.app_check_project_number
        apps = config.app_check_apps
        return failure(:not_configured) if project_number.blank? || apps.blank?

        header = JWT.decode(token, nil, false).last
        return failure(:malformed) unless header["alg"] == ALGORITHM && header["typ"] == TYPE

        key = signing_key(header["kid"])
        return failure(:bad_signature) unless key

        app_id = verified_claims(token, key, project_number)["sub"]
        client = apps[app_id]
        return failure(:wrong_app) unless client

        success(app_id: app_id, client: client)
      rescue KeysUnavailable
        failure(:keys_unavailable)
      rescue JWT::SignatureError
        failure(:bad_signature)
      rescue JWT::ExpiredSignature
        failure(:expired)
      rescue JWT::InvalidIssuerError
        failure(:wrong_issuer)
      rescue JWT::InvalidAudError
        failure(:wrong_audience)
      rescue JWT::DecodeError
        failure(:malformed)
      end

      def self.reset_key_cache!
        KEY_CACHE_LOCK.synchronize do
          @keys = nil
          @keys_fetched_at = nil
          @last_fetch_at = nil
        end
      end

      # ALGORITHM is a constant, never the token's own alg, and verify_iat is
      # left out on purpose: see Services::JwtValidationService. exp is required
      # because the gem checks it only when it is there.
      def self.verified_claims(token, key, project_number)
        JWT.decode(token, key, true, {
          algorithm: ALGORITHM,
          iss: "#{ISSUER_PREFIX}#{project_number}",
          verify_iss: true,
          aud: "projects/#{project_number}",
          verify_aud: true,
          verify_expiration: true,
          required_claims: ["exp"]
        }).first
      end

      # The public key for a kid, or nil when Google does not list it. Cached in
      # the process, as JwtValidationService does and for the same reasons.
      #
      # The cooldown gates every fetch, not only the one for an unknown kid.
      # This runs on every app request, and requests wait here for the lock: if
      # each of them retried a fetch that is timing out, they would queue up
      # behind one another and tie up the web server until Google recovered.
      def self.signing_key(kid)
        KEY_CACHE_LOCK.synchronize do
          cooling_down = @last_fetch_at && Time.current < @last_fetch_at + UNKNOWN_KID_REFETCH_COOLDOWN
          known = keys_younger_than?(KEY_REFRESH_AFTER) && @keys.key?(kid)
          fetch_keys unless known || cooling_down
          raise KeysUnavailable unless keys_younger_than?(KEY_TTL)

          @keys[kid]
        end
      end

      def self.keys_younger_than?(age) = @keys.present? && Time.current < @keys_fetched_at + age

      # Replaces the cached keys. When the fetch fails the cached ones stay, and
      # signing_key decides whether they are still young enough to use.
      def self.fetch_keys
        # Before the request, not after: a timeout raises out of Faraday.get,
        # and the cooldown matters most then.
        @last_fetch_at = Time.current
        response = Faraday.get(JWKS_URL) do |req|
          req.options.open_timeout = 2
          req.options.timeout = 5
        end
        raise KeysUnavailable, "HTTP #{response.status}" unless response.success?

        keys = JWT::JWK::Set.new(JSON.parse(response.body)).to_h { |jwk| [jwk[:kid], jwk.verify_key] }
        raise KeysUnavailable, "empty key set" if keys.empty?

        @keys = keys
        @keys_fetched_at = Time.current
      rescue KeysUnavailable, Faraday::Error, JSON::ParserError, JWT::Error, ArgumentError, OpenSSL::OpenSSLError => e
        Rails.logger.warn("App Check keys could not be fetched: #{e.class}: #{e.message}")
      end

      def self.success(data) = Result.new(success?: true, data: data, errors: [])

      def self.failure(reason) = Result.new(success?: false, data: nil, errors: [reason])

      private_class_method :verified_claims, :signing_key, :keys_younger_than?, :fetch_keys, :success, :failure
    end
  end
end
