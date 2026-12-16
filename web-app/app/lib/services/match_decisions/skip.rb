# frozen_string_literal: true

module Services
  module MatchDecisions
    # Hands a match decision to a person: it stays open and gains the agent's
    # reason, and its lease is cleared. Judged in this order, so an agent with a
    # stale token always hears "conflict": state (only an open decision not
    # already waiting can be skipped), then the lease, then the reason.
    class Skip
      Lease = ::Services::WorkQueue::Lease

      def self.call(decision:, user:, reason:, lease_token: nil, via: "api")
        via = Lease.via!(via)

        ::MatchDecision.transaction do
          decision.lock!
          unless decision.awaiting_review? && !decision.needs_person?
            return Lease.failure(:conflict, "only an open decision can be skipped; this one is closed or already waits for a person: drop it and move on")
          end
          if (failed = Lease.holder_failure(decision, lease_token, via, held: decision.held?))
            return failed
          end
          if (failed = Lease.note_failure(reason, required: true))
            return failed
          end

          decision.update!({needs_human_at: Time.current, needs_human_reason: reason}.merge(Lease.released))
        end

        Lease.success(decision.reload)
      end
    end
  end
end
