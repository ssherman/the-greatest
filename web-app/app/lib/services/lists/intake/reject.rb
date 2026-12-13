# frozen_string_literal: true

module Services
  module Lists
    module Intake
      # Closes a claimed list as not worth ranking: status rejected, lease
      # cleared, the open audit released with the reason as its note.
      class Reject
        Lease = ::Services::WorkQueue::Lease

        def self.call(list:, user:, reason:, lease_token:, duplicate_of_list_id: nil, via: "api")
          via = Lease.via!(via)

          ::Books::List.transaction do
            list.lock!
            unless ::Services::Lists::Intake::Queue.held?(list) && list.unapproved?
              return Lease.failure(:conflict, "list #{list.id} is not claimed from the unapproved-lists queue")
            end
            if (failed = Lease.lease_failure(list, lease_token, via))
              return failed
            end
            if (failed = Lease.note_failure(reason, required: true))
              return failed
            end
            if duplicate_of_list_id && (duplicate_of_list_id == list.id || !::Books::List.exists?(id: duplicate_of_list_id))
              return Lease.failure(:invalid, "duplicate_of_list_id must name another books list")
            end

            note = duplicate_of_list_id ? "#{reason}\nduplicate of list #{duplicate_of_list_id}" : reason
            list.update!({status: :rejected}.merge(Lease.released))
            release_audit(list, user, note)
          end

          Lease.success(list.reload)
        end

        def self.release_audit(list, user, note)
          audit = ::ListAudit.in_progress.find_by(list_id: list.id)
          ::Services::Lists::Audits::Release.call(audit: audit, user: user, note: note, admin: true) if audit
        end
        private_class_method :release_audit
      end
    end
  end
end
