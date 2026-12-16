# frozen_string_literal: true

module Services
  module MatchDecisions
    # The agent work queue over match decisions that need review. The
    # claim-and-lease rules live in Services::WorkQueue; this says which
    # decisions an agent may be handed, in what order, and what giving up on
    # one means.
    class Queue
      ABANDONED = "abandoned by agents"
      LEASE = 1.hour

      # Decisions an agent can settle: flagged, not a verify run, not waiting
      # for a person, and not one of the two kinds research cannot settle
      # (a link whose AI call failed, a create whose record does not exist yet).
      def self.claimable(domain)
        entries = DataImporters::FinderRegistry.for_domain(domain)
        # An empty list would make the first where.not clause below
        # (finder IN (NULL) AND decided_by = fallback) null for a fallback row, and
        # a null condition drops the row, so a domain without link finders gets a stand-in.
        links = entries.select(&:external_link?).map(&:finder).presence || [""]

        ::MatchDecision.needing_review
          .where(verify: false, needs_human_at: nil, finder: entries.map(&:finder))
          .where.not("match_decisions.finder IN (?) AND match_decisions.decided_by = ?", links, ::MatchDecision.decided_bies[:fallback])
          .where.not("match_decisions.finder NOT IN (?) AND match_decisions.outcome = ? AND match_decisions.record_id IS NULL",
            links, ::MatchDecision.outcomes[:unmatched])
          # One author is never worked by two agents. Closed rows count: rejecting
          # a link closes it and re-runs the link step seconds later, which can
          # flag a new decision while the first agent is still moving books.
          .where(<<~SQL.squish, now: Time.current)
            NOT EXISTS (SELECT 1 FROM match_decisions held
              WHERE held.subject_type = match_decisions.subject_type AND held.subject_id = match_decisions.subject_id
                AND held.id <> match_decisions.id AND held.lease_expires_at > :now)
          SQL
      end

      # Claimable and not held right now: what a claim would hand out.
      def self.waiting(domain) = WorkQueue::Lease.unleased(claimable(domain))

      # Open decisions the agents gave up on or skipped.
      def self.needing_a_person(domain)
        ::MatchDecision.needing_a_person.where(verify: false, finder: DataImporters::FinderRegistry.for_domain(domain).map(&:finder))
      end

      def self.definition(domain)
        WorkQueue::Definition.new(
          model: ::MatchDecision,
          claimable: -> { claimable(domain) },
          order: [:created_at, :id],
          lease_duration: LEASE,
          # The token stays: a third holder may still be finishing a long split,
          # and its matching late token must still be able to record the result.
          # An earlier reason is kept, with this one on a new line after it.
          give_up: ->(ids) {
            now = Time.current
            ::MatchDecision.where(id: ids).update_all([<<~SQL.squish, ABANDONED, ABANDONED, now, now])
              needs_human_reason = CASE WHEN needs_human_reason IS NULL OR needs_human_reason = '' THEN ?
                ELSE needs_human_reason || E'\\n' || ? END,
              needs_human_at = ?, lease_expires_at = NULL, updated_at = ?
            SQL
          }
        )
      end

      # `entity` is a registry label such as "viaf-link"; one that matches no
      # label is ignored, as on the list tool.
      def self.claim(user:, domain:, limit: WorkQueue::Claim::DEFAULT_LIMIT, entity: nil)
        finder = DataImporters::FinderRegistry::ENTRIES.find { |entry| entry.label.parameterize == entity.to_s }&.finder
        WorkQueue::Claim.call(
          queue: definition(domain), user: user, limit: limit,
          scope: finder ? ->(relation) { relation.where(finder: finder) } : nil
        )
      end

      # Back to the agents, keeping the reason. False unless the decision is
      # still waiting for a person.
      def self.return_to_queue(decision)
        returned = ::MatchDecision.needing_a_person.where(id: decision.id)
          .update_all(needs_human_at: nil, claims: 0, updated_at: Time.current) == 1
        decision.reload if returned
        returned
      end
    end
  end
end
