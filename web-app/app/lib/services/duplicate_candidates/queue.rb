# frozen_string_literal: true

module Services
  module DuplicateCandidates
    # The agent work queue over pending duplicate pairs. The claim-and-lease
    # rules live in Services::WorkQueue; this says which pairs an agent may be
    # handed, in what order, and what giving up on one means. Music and games
    # have no agent queue: their pairs are only ever worked on the admin page.
    class Queue
      ABANDONED = WorkQueue::Handover::ABANDONED
      LEASE = 1.hour

      # Pending pairs of the domain's finder models that are not waiting for a
      # person and name no record a re-import is about to delete.
      def self.claimable(domain)
        models = DataImporters::FinderRegistry.models_for(domain)
        BeingRebuilt.exclude(::DuplicateCandidate.pending.where(item_type: models, needs_human_at: nil))
      end

      # Claimable and not held right now: what a claim would hand out.
      def self.waiting(domain) = WorkQueue::Lease.unleased(claimable(domain))

      # Open pairs the agents gave up on or skipped.
      def self.needing_a_person(domain)
        ::DuplicateCandidate.needing_a_person.where(item_type: DataImporters::FinderRegistry.models_for(domain))
      end

      def self.definition(domain)
        WorkQueue::Definition.new(
          model: ::DuplicateCandidate,
          claimable: -> { claimable(domain) },
          order: [:created_at, :id],
          lease_duration: LEASE,
          give_up: ->(ids) { WorkQueue::Handover.give_up(::DuplicateCandidate, ids) }
        )
      end

      # `item_type` is a class name such as "Books::Author".
      def self.claim(user:, domain:, limit: WorkQueue::Claim::DEFAULT_LIMIT, item_type: nil)
        WorkQueue::Claim.call(
          queue: definition(domain), user: user, limit: limit,
          scope: item_type.present? ? ->(relation) { relation.where(item_type: item_type) } : nil
        )
      end

      # Back to the agents, keeping the reason. False unless the pair is still
      # waiting for a person.
      def self.return_to_queue(pair) = WorkQueue::Handover.return_to_queue(pair)
    end
  end
end
