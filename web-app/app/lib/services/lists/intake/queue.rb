# frozen_string_literal: true

module Services
  module Lists
    module Intake
      # The agent work queue over unapproved books lists. The claim-and-lease
      # rules live in Services::WorkQueue; this says which lists are waiting, in
      # what order, and what handing one out means: claiming a list opens a
      # ListAudit on it, in the same transaction as the lease.
      class Queue
        ABANDONED = "abandoned by agents"
        MAX_LIMIT = 3

        # Lists that need no human decision before an agent may audit them.
        def self.claimable
          ::Books::List.unapproved
            .where(auto_generated_kind: nil, needs_human_at: nil, activate_after_audit: false)
            .where("lists.wizard_state IS NULL OR lists.wizard_state = '{}'::jsonb")
            .where.not(id: ::ListAudit.open.select(:list_id))
        end

        def self.definition(user:)
          WorkQueue::Definition.new(
            model: ::Books::List,
            claimable: -> { claimable },
            # Reader submissions first (oldest first), then the backlog by id.
            order: [
              Arel.sql("(lists.submitted_at IS NULL AND lists.submitted_by_id IS NULL)"),
              Arel.sql("CASE WHEN lists.submitted_at IS NULL AND lists.submitted_by_id IS NULL THEN NULL ELSE COALESCE(lists.submitted_at, lists.created_at) END"),
              :id
            ],
            lease_duration: ::ListAudit::LEASE,
            give_up: ->(ids) { give_up(ids) },
            keep: ->(row) { keep(user, row) }
          )
        end

        def self.claim(user:, limit: 1, list_id: nil)
          unless limit.is_a?(Integer) && (1..MAX_LIMIT).cover?(limit)
            return WorkQueue::Lease.failure(:invalid, "limit must be between 1 and #{MAX_LIMIT}")
          end
          return WorkQueue::Claim.call(queue: definition(user: user), user: user, limit: limit) unless list_id

          claim_one(user: user, list_id: list_id)
        end

        # Lists still waiting for an agent: one COUNT.
        def self.waiting_count = unleased(claimable).count

        def self.counts
          waiting = unleased(claimable)
          {
            waiting: waiting_count,
            submissions: waiting.where("lists.submitted_at IS NOT NULL OR lists.submitted_by_id IS NOT NULL").count,
            needs_human: ::Books::List.unapproved.where.not(needs_human_at: nil).count
          }
        end

        def self.return_to_queue(list)
          list.update_columns(needs_human_at: nil, claims: 0, updated_at: Time.current)
        end

        # The list was claimed and not closed, whether or not the lease is live.
        def self.held?(list)
          list.unapproved? && list.lease_token.present?
        end

        # Whether a one-list claim would accept this list (it may still be held).
        def self.claimable_by_id?(list)
          list.is_a?(::Books::List) && list.unapproved? && list.auto_generated_kind.nil? &&
            !list.activate_after_audit && list.wizard_state.blank?
        end

        def self.claim_one(user:, list_id:)
          list = ::Books::List.unapproved.find_by(id: list_id)
          return conflict(list_id) unless list && claimable_by_id?(list)

          # A person is sending the list back: forget the give-up, unless an
          # agent or an audit holds it right now. One transaction, so a lost
          # claim rolls the reset back too.
          result = nil
          ::Books::List.transaction(requires_new: true) do
            now = Time.current
            ::Books::List.where(id: list.id)
              .where("lists.lease_expires_at IS NULL OR lists.lease_expires_at <= ?", now)
              .where.not(id: ::ListAudit.open.select(:list_id))
              .update_all(needs_human_at: nil, claims: 0, updated_at: now)

            result = WorkQueue::Claim.call(
              queue: definition(user: user), user: user, limit: 1,
              scope: ->(relation) { relation.where(id: list.id) }
            )
            if result.success? && result.data[:items].empty?
              result = conflict(list.id)
              raise ActiveRecord::Rollback
            end
          end
          result
        end
        private_class_method :claim_one

        def self.conflict(list_id)
          WorkQueue::Lease.failure(:conflict, "list #{list_id} cannot be claimed: another agent or an open audit holds it, or it is not an unapproved list an agent may take (auto-generated, being built in the wizard, or created by create_admin_list)")
        end
        private_class_method :conflict

        def self.unleased(relation)
          relation.where("lists.lease_expires_at IS NULL OR lists.lease_expires_at <= ?", Time.current)
        end
        private_class_method :unleased

        def self.give_up(ids)
          now = Time.current
          ::Books::List.where(id: ids).update_all({needs_human_at: now, updated_at: now}.merge(WorkQueue::Lease.released))
          ::ListAudit.expired.where(list_id: ids).includes(:list).find_each do |audit|
            after = ::Services::Lists::Audits::Snapshot.call(audit.list)
            audit.update_columns(
              status: ::ListAudit.statuses[:released], finished_at: now, note: ABANDONED, updated_at: now,
              after: after, field_changes: audit.before.present? ? ::Services::Lists::Audits::Diff.call(before: audit.before, after: after) : {}
            )
          end
        end
        private_class_method :give_up

        # Opens the audit inside the claim's transaction. A list that cannot be
        # audited goes back to the queue, not out to an agent.
        def self.keep(user, row)
          started = ::Services::Lists::Audits::Start.call(user: user, list: row, from_intake_claim: true)
          if started.success?
            row.update_columns(items_need_revision: true, updated_at: Time.current)
            true
          else
            # Never handed out: undo the claim, including its count.
            row.update_columns(WorkQueue::Lease.released.merge(claimed_by_id: nil, claims: [row.claims - 1, 0].max, updated_at: Time.current))
            false
          end
        end
        private_class_method :keep
      end
    end
  end
end
