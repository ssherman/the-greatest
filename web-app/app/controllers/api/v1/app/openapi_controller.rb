# frozen_string_literal: true

module Api
  module V1
    module App
      # GET /api/v1/app/openapi.json: the mobile app's contract. Public and
      # cacheable like Api::V1::OpenapiController, so not a BaseController
      # subclass: that base wants an App Check token, and this file is read by
      # client generators and people, not by the app.
      class OpenapiController < ActionController::API
        include CurrentDomain
        include VisitorIp
        include ::Api::ErrorRendering

        before_action :enforce_ip_window!

        def show
          expires_in 1.hour, public: true
          render json: ::Api::OpenapiDocument.for_host(::Api::Host.base_url, domain: Current.domain, document: :app)
        end

        private

        # Headers only on the 429, as on the public document: a cached copy
        # carrying one caller's remaining count would mislead the next.
        def enforce_ip_window!
          verdict = ::Services::Api::RateLimiter.hit_unauthenticated(visitor_ip)
          return unless verdict.exceeded?

          apply_rate_limit_headers(verdict)
          render_rate_limited(verdict)
        end
      end
    end
  end
end
