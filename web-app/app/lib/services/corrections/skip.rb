module Services
  module Corrections
    # Hands a correction to a human: pending -> needs_human with the agent's
    # reason. Fields stay untouched. Only a pending row can be skipped, so a
    # needs_human row (already skipped) or a closed one is a :conflict.
    class Skip
      Lease = ::Services::WorkQueue::Lease

      def self.call(correction:, user:, reason:, via: "api", lease_token: nil)
        via = Lease.via!(via)

        ::Correction.transaction do
          correction.lock!
          return Lease.failure(:conflict, "only a pending correction can be skipped") unless correction.pending?
          if (failed = Lease.lease_failure(correction, lease_token, via))
            return failed
          end
          if (failed = Lease.note_failure(reason, required: true))
            return failed
          end

          correction.update!({status: :needs_human, resolution_notes: reason}.merge(Lease.released))
        end

        Lease.success(correction.reload)
      end
    end
  end
end
