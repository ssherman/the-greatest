# frozen_string_literal: true

module Api
  module V1
    module Admin
      module Books
        # What every controller that serves an agent work queue (Services::WorkQueue)
        # parses and renders the same way: the lease token, the claim limit, the skip
        # reason, and a failed Result as a 409 or 422. Root-anchor every ::Books::
        # reference in this namespace.
        module LeasedQueue
          extend ActiveSupport::Concern

          LEASE_TOKEN_LIMIT = 100

          private

          def lease_token_param = text_param!(:lease_token, required: false, max_length: LEASE_TOKEN_LIMIT)

          # Absent or null is the default; anything but an integer in range is a 400.
          def claim_limit
            limit = params[:limit]
            return ::Services::WorkQueue::Claim::DEFAULT_LIMIT if limit.nil?

            max = ::Services::WorkQueue::Claim::MAX_LIMIT
            unless limit.is_a?(Integer) && (1..max).cover?(limit)
              raise ::Api::Page::InvalidParameter, "limit must be an integer from 1 to #{max}"
            end

            limit
          end

          # A string, or a 400. Whether it is usable is the service's to say (a 422).
          def skip_reason_param
            reason = params[:reason]
            raise ::Api::Page::InvalidParameter, "reason must be a string" unless reason.is_a?(String)

            reason
          end

          # :conflict is a 409; every other failure is a 422.
          def render_failure(result)
            error = result.errors.first
            code = (error[:code] == :conflict) ? :conflict : :unprocessable
            render_problem(::Api::Problem.new(code, detail: error[:detail]))
          end
        end
      end
    end
  end
end
