# frozen_string_literal: true

module Api
  module V1
    module Admin
      module Books
        # GET /api/v1/admin/agent_queues -- the books agent queues in work order, each with its waiting count,
        # lease, batch size and single-batch prompt. Read-only; it claims nothing.
        #
        # Query: claims_per_session (1..5, default 1) and claims[<key>] (1..5, known keys only). This is the
        # boundary: the catalog takes String keys and Integer values and does not check them.
        # Root-anchor every ::Books:: and ::Services:: reference in this namespace.
        class AgentQueuesController < BaseController
          include EnrichmentQueueSupport

          require_scopes index: "books:admin:read"

          Catalog = ::Services::AgentQueues::Catalog
          CLAIMS_RANGE = (1..5)

          def index
            render json: {data: Catalog.call(domain: DOMAIN, claims: per_queue_claims, default_claims: default_claims)}
          end

          private

          def default_claims
            raw = params[:claims_per_session]
            return 1 if raw.nil?

            claim_count(raw, "claims_per_session")
          end

          def per_queue_claims
            raw = params[:claims]
            return {} if raw.nil?

            invalid!("claims must be a map of queue key to a number from 1 to 5.") unless raw.is_a?(ActionController::Parameters)
            raw.to_unsafe_h.each_with_object({}) do |(key, value), claims|
              invalid!("Unknown queue #{key}.") unless Catalog::KEYS.include?(key)
              claims[key] = claim_count(value, "claims[#{key}]")
            end
          end

          def claim_count(raw, name)
            value = Integer(raw.to_s, 10, exception: false) if raw.is_a?(String)
            invalid!("#{name} must be an integer from 1 to 5.") unless value && CLAIMS_RANGE.cover?(value)
            value
          end
        end
      end
    end
  end
end
