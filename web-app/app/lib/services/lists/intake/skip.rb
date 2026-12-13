# frozen_string_literal: true

module Services
  module Lists
    module Intake
      # Hands a claimed list to a person: needs_human_at is set, the lease is
      # cleared and the open audit is released with the agent's reason.
      class Skip
        Lease = ::Services::WorkQueue::Lease

        def self.call(list:, user:, reason:, lease_token:, via: "api")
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

            list.update!({needs_human_at: Time.current}.merge(Lease.released))
            audit = ::ListAudit.in_progress.find_by(list_id: list.id)
            ::Services::Lists::Audits::Release.call(audit: audit, user: user, note: reason, admin: true) if audit
          end

          Lease.success(list.reload)
        end
      end
    end
  end
end
