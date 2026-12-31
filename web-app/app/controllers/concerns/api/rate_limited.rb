# frozen_string_literal: true

module Api
  # Counts the authenticated request against its account's windows and answers
  # 429 when one is exhausted. Headers are set here, in the before_action, so
  # every later render -- success, 404, 429 -- carries them without an
  # after_action. Requires current_principal (Api::Authentication) to have run
  # and the rendering helpers from Api::ErrorRendering, plus VisitorIp.
  #
  # A guest of the mobile app also counts on its network address, a ceiling
  # against floods. It counts there only while it is within its own windows:
  # otherwise one looping install would go on spending the ceiling its neighbours
  # share after it is already being refused. Headers describe the guest's own
  # windows unless the address is what refuses.
  #
  # A request dispatched in-process by the MCP server (Api::DispatchedRequest)
  # is not counted: the outer /api/mcp POST already took its one hit and its
  # response carries the headers. Such a request therefore sets no headers and
  # counts nothing here. The MCP dispatcher is the only writer of the dispatched
  # flag, and no client header can set it.
  module RateLimited
    extend ActiveSupport::Concern

    included do
      before_action :enforce_rate_limit!
    end

    private

    def enforce_rate_limit!
      return if ::Api::DispatchedRequest.dispatched?(request.env)

      verdict = Services::Api::RateLimiter.hit(current_principal)
      verdict = exceeded_address_verdict || verdict if current_principal.guest? && !verdict.exceeded?
      apply_rate_limit_headers(verdict)
      return unless verdict.exceeded?

      render_rate_limited(verdict)
    end

    # Counts the request on its address. nil unless that window refuses it.
    def exceeded_address_verdict
      verdict = Services::Api::RateLimiter.hit_ip(:app_guest_address, visitor_ip)
      verdict if verdict.exceeded?
    end
  end
end
