module Services
  module Lists
    module Audits
      class Release
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        def self.call(audit:, user:, note: nil, admin: false, lease_token: nil)
          audit.list.with_lock do
            audit.with_lock do
              allowed = admin || audit.user_id == user.id
              unless audit.in_progress? && allowed
                next Result.new(success?: false, data: {conflict: true}, errors: ["Audit #{audit.id} cannot be released by you"])
              end

              list = audit.list
              held = ::Services::Lists::Intake::Queue.held?(list)
              if held && !admin && (failed = ::Services::WorkQueue::Lease.lease_failure(list, lease_token, "api"))
                next Result.new(success?: false, data: {conflict: true}, errors: [failed.errors.first[:detail]])
              end

              after = ::Services::Lists::Audits::Snapshot.call(list)
              audit.update!(
                status: :released, finished_at: Time.current,
                after: after, field_changes: audit.before.present? ? ::Services::Lists::Audits::Diff.call(before: audit.before, after: after) : {},
                note: [audit.note.presence, note.presence].compact.join("\n").presence
              )
              list.update!(::Services::WorkQueue::Lease.released) if held
              Result.new(success?: true, data: {audit: audit}, errors: [])
            end
          end
        end
      end
    end
  end
end
