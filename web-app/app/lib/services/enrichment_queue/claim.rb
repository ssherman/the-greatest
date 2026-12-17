# frozen_string_literal: true

module Services
  module EnrichmentQueue
    # Hands an agent a batch of queue rows under one lease token. The claim and
    # lease rules are Services::WorkQueue::Claim's; this says which rows of a
    # kind may be handed out and what closing one means.
    #
    # user is required but may be nil: the paid research worker passes nil, as it
    # has no admin behind it. A caller must say so rather than forget it.
    #
    # A row abandoned MAX_ATTEMPTS times is closed, a row whose record is gone
    # is deleted, and a row whose gap was filled meanwhile is closed too.
    class Claim
      def self.call(kind:, user:, limit: WorkQueue::Claim::DEFAULT_LIMIT)
        type = Registry.fetch(kind)
        WorkQueue::Claim.call(queue: definition(kind, type), user: user, limit: limit)
      rescue Registry::UnknownKind => e
        WorkQueue::Lease.failure(:invalid, e.message)
      end

      def self.definition(kind, type)
        WorkQueue::Definition.new(
          model: ::EnrichmentRequest,
          claimable: -> { ::EnrichmentRequest.for_kind(kind).claimable },
          order: [:priority, :id],
          counter: :attempts,
          max_claims: ::EnrichmentRequest::MAX_ATTEMPTS,
          lease_duration: ::EnrichmentRequest::LEASE,
          claim_columns: {status: :claimed},
          give_up: ->(ids) { ::EnrichmentRequest.where(id: ids).update_all(closing(status: :skipped, outcome: "abandoned")) },
          keep: ->(row) { keep?(row, type) }
        )
      end

      # False when the queue closed the row itself instead of handing it out.
      def self.keep?(row, type)
        record = row.enrichable
        if record.nil?
          row.delete
          false
        elsif type.still_needed?(record)
          true
        else
          ::EnrichmentRequest.where(id: row.id).update_all(closing(status: :done, outcome: "no_longer_needed"))
          false
        end
      end

      def self.closing(status:, outcome:)
        now = Time.current
        {status: status, outcome: outcome, resolved_via: :system, resolved_at: now, updated_at: now,
         lease_token: nil, lease_expires_at: nil}
      end

      private_class_method :definition, :keep?, :closing
    end
  end
end
