# frozen_string_literal: true

module Services
  module WorkQueue
    # The "needs a person" life cycle every queue shares: an agent skips a row,
    # agents give up on a row, a person returns a row to the agents. Works on
    # any model that includes AgentQueued and has lease_token, lease_expires_at,
    # needs_human_at, needs_human_reason, claims and updated_at.
    module Handover
      Lease = ::Services::WorkQueue::Lease

      ABANDONED = "abandoned by agents"

      module_function

      # Hands a row to a person: it stays open and gains the agent's reason, and
      # its lease is cleared. Judged in this order, so an agent with a stale
      # token always hears "conflict": state (only an open row not already
      # waiting can be skipped), then the lease, then the reason.
      def skip(row:, reason:, lease_token: nil, via: "api")
        via = Lease.via!(via)

        row.class.transaction do
          row.lock!
          unless row.queue_open? && !row.needs_person?
            return Lease.failure(:conflict, "only an open item can be skipped; this one is closed or already waits for a person: drop it and move on")
          end
          if (failed = Lease.holder_failure(row, lease_token, via, held: row.held?))
            return failed
          end
          if (failed = Lease.note_failure(reason, required: true))
            return failed
          end

          row.update!({needs_human_at: Time.current, needs_human_reason: reason}.merge(Lease.released))
        end

        Lease.success(row.reload)
      end

      # Marks the rows as waiting for a person, in one UPDATE. The token stays:
      # a third holder may still be finishing a long piece of work, and its
      # matching late token must still be able to record the result. An earlier
      # reason is kept, with this one on a new line after it.
      def give_up(model, ids)
        now = Time.current
        table = model.quoted_table_name
        model.where(id: ids).update_all([<<~SQL.squish, ABANDONED, ABANDONED, now, now])
          needs_human_reason = CASE WHEN #{table}.needs_human_reason IS NULL OR #{table}.needs_human_reason = '' THEN ?
            ELSE #{table}.needs_human_reason || E'\\n' || ? END,
          needs_human_at = ?, lease_expires_at = NULL, updated_at = ?
        SQL
      end

      # Back to the agents, keeping the reason. False unless the row is still
      # waiting for a person.
      def return_to_queue(row)
        returned = row.class.needing_a_person.where(id: row.id)
          .update_all(needs_human_at: nil, claims: 0, updated_at: Time.current) == 1
        row.reload if returned
        returned
      end
    end
  end
end
