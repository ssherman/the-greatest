module Services
  module Corrections
    # Closes a correction as rejected: every proposed field rejected, nothing
    # written to the record. Check order matches Applier: state, lease, note.
    # ::Correction is root-anchored -- see Applier.
    class Reject
      Lease = ::Services::WorkQueue::Lease

      def self.call(correction:, user:, note:, via: "admin_ui", lease_token: nil)
        via = Lease.via!(via)

        ::Correction.transaction do
          correction.lock!
          return Lease.failure(:conflict, Applier::ALREADY_RESOLVED) unless correction.unresolved?
          if (failed = Lease.lease_failure(correction, lease_token, via))
            return failed
          end
          if (failed = Lease.note_failure(note, required: via == "api"))
            return failed
          end

          correction.correction_fields.update_all(status: ::CorrectionField.statuses[:rejected], updated_at: Time.current)
          correction.update!(
            {status: :rejected, resolved_by: user, resolved_at: Time.current,
             resolution_notes: note.presence || correction.resolution_notes}.merge(Lease.released)
          )
        end

        Lease.success(correction.reload)
      end
    end
  end
end
