# frozen_string_literal: true

module Services
  module Corrections
    # The agent work queue over pending corrections. The claim-and-lease rules
    # live in Services::WorkQueue; this only says which rows are claimable, how
    # they are ordered, and what giving up on one means.
    class Queue
      ABANDONED = "abandoned by agents"

      def self.definition
        WorkQueue::Definition.new(
          model: ::Correction,
          claimable: -> { ::Correction.pending },
          order: [:created_at, :id],
          give_up: ->(ids) {
            ::Correction.where(id: ids).update_all(
              {status: ::Correction.statuses[:needs_human], resolution_notes: ABANDONED}.merge(WorkQueue::Lease.released)
            )
          }
        )
      end

      def self.claim(user:, domain:, limit: WorkQueue::Claim::DEFAULT_LIMIT)
        types = TypeRegistry.types_for_domain(domain)
        WorkQueue::Claim.call(
          queue: definition, user: user, limit: limit,
          scope: ->(relation) { relation.where(correctable_type: types) }
        )
      end
    end
  end
end
