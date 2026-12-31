# frozen_string_literal: true

module Api
  module V1
    module App
      # The endpoints that hand the mobile app its credentials, take them back,
      # or are called before it has any. Not an ::Api::V1::BaseController
      # subclass on purpose: that base wants a live bearer token, and a request
      # here may rightly carry none, or a dead one. What every request must
      # prove instead is that it comes from our app.
      #
      # MeController is not one of these: it needs a signed-in reader, so it is
      # authenticated like the rest of the API.
      class BaseController < ActionController::API
        include CurrentDomain
        include Cacheable
        include VisitorIp
        include ::Api::ErrorRendering

        before_action :prevent_caching
        before_action :verify_app_check!

        private

        # Sets @app_client, "ios" or "android", from the verified token: the
        # only source for it, never the request body.
        #
        # A refusal counts on the per-IP failure window, as Api::Authentication
        # counts one, and is a 429 once that is exhausted. The window is not
        # looked at before verifying: a real phone behind a busy address must
        # get through. Having no keys is our outage, so it counts nowhere.
        def verify_app_check!
          token = request.headers[::Services::Api::AppCheck::HEADER]
          result = ::Services::Api::AppCheck.verify(token)
          return @app_client = result.data.fetch(:client) if result.success?

          reason = result.errors.first
          if reason == :keys_unavailable
            return render_problem(::Api::Problem.new(:service_unavailable, detail: "App verification is unavailable right now. Try again shortly."))
          end

          # No token at all is any stray request, not an app that failed.
          Rails.logger.info("event=api_app_check_refused reason=#{reason}") if token.present?
          enforce_ip_window!(:unauthenticated)
          return if performed?

          render_problem(::Api::Problem.new(:app_check_failed, detail: "This request could not be verified as coming from the app."))
        end

        # Not checked in any way: it may be dead, malformed, or nil.
        def bearer_secret = ::Services::Api::Authenticator.bearer_value(request)

        # Counts the request on that window and renders the 429 when it is over.
        def enforce_ip_window!(window)
          verdict = ::Services::Api::RateLimiter.hit_ip(window, visitor_ip)
          return unless verdict.exceeded?

          apply_rate_limit_headers(verdict)
          render_rate_limited(verdict)
        end
      end
    end
  end
end
