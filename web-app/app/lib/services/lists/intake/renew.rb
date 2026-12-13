# frozen_string_literal: true

module Services
  module Lists
    module Intake
      # Pushes a live claim out another lease period, on the list and on its
      # open audit together. An expired claim cannot be renewed: claim again.
      class Renew
        Lease = ::Services::WorkQueue::Lease

        def self.call(list:, lease_token:)
          ::Books::List.transaction do
            list.lock!
            unless ::Services::Lists::Intake::Queue.held?(list) && list.unapproved?
              return Lease.failure(:conflict, "list #{list.id} is not claimed from the unapproved-lists queue")
            end
            if (failed = Lease.lease_failure(list, lease_token, "api"))
              return failed
            end

            expires_at = Time.current + ::ListAudit::LEASE
            list.update!(lease_expires_at: expires_at)
            ::ListAudit.in_progress.where(list_id: list.id).update_all(lease_expires_at: expires_at, updated_at: Time.current)
            Lease.success(list: list, lease_expires_at: expires_at)
          end
        end
      end
    end
  end
end
