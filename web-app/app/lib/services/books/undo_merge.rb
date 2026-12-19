# frozen_string_literal: true

module Services
  module Books
    # Undoes one book or author merge from its Books::MergeSnapshot: puts back what
    # the merge did, only where nothing has changed it since, and reports every place
    # that rule held something back (docs/superpowers/specs/2026-12-18-merge-undo-design.md,
    # "Undo"). The row walk is Restore; the work after commit is FollowUps.
    #
    # Must not be called from inside a caller's transaction: the follow-ups would run
    # before the real commit.
    class UndoMerge
      Result = Struct.new(:success?, :data, :errors, keyword_init: true)

      MODELS = {"Books::Book" => "::Books::Book", "Books::Author" => "::Books::Author"}.freeze

      # Raised inside the transaction to roll it back with a refusal.
      class Refused < StandardError
        attr_reader :reason

        def initialize(reason, message)
          @reason = reason
          super(message)
        end
      end

      # same_work: the two records ARE the same work and the merge only kept the wrong
      # one (a translation survived instead of the English edition). The pair goes back
      # to the queue instead of being dismissed, so it can be merged the right way round.
      def self.call(item_type:, source_id:, note:, dry_run: false, same_work: false)
        new(item_type: item_type, source_id: source_id, note: note, dry_run: dry_run, same_work: same_work).call
      end

      def initialize(item_type:, source_id:, note:, dry_run: false, same_work: false)
        @item_type = item_type
        @model = MODELS.fetch(item_type).constantize
        @source_id = source_id.to_i
        @note = note
        @dry_run = dry_run
        @same_work = same_work
      end

      def call
        report = nil
        # requires_new: a savepoint, so a dry run's rollback is real even when a caller
        # wrapped this in a transaction of its own.
        ActiveRecord::Base.transaction(requires_new: true) do
          report = undo
          raise ActiveRecord::Rollback if @dry_run
        end

        return success(nil, report) if @dry_run

        FollowUps.call(snapshot: @snapshot)
        success(@model.find(@source_id), report)
      rescue Refused => refusal
        Result.new(success?: false, data: {reason: refusal.reason}, errors: [refusal.message])
      end

      private

      def undo
        @snapshot = ::Books::MergeSnapshot.live.lock.find_by(item_type: @item_type, source_id: @source_id)
        refuse(:not_found, "No merge of #{@item_type} #{@source_id} is waiting to be undone") unless @snapshot
        unless @model.lock.find_by(id: @snapshot.target_id)
          refuse(:survivor_gone, "#{@item_type} #{@snapshot.target_id}, the record it was merged into, no longer exists")
        end
        refuse(:source_taken, "A #{@item_type} with id #{@source_id} already exists") if @model.exists?(@source_id)

        report = Restore.call(snapshot: @snapshot)
        # The source row is the parent of everything else; without it the undo is not one.
        refuse(:source_taken, source_refusal(report)) unless @model.exists?(@source_id)

        delete_redirects
        @same_work ? reopen_pair(report) : dismiss_pair(report)
        @snapshot.update!(undone_at: Time.current, undone_by_id: Current.acting_user&.id, undo_note: @note, undo_report: report)
        report
      end

      def refuse(reason, message)
        raise Refused.new(reason, message)
      end

      def source_refusal(report)
        entry = report["held_back"].find { |held| held["table"] == @model.table_name && held["id"] == @source_id }
        if entry && entry["reason"] == "gone"
          "#{@item_type} #{@source_id} could not be put back: a record it depends on no longer exists"
        else
          "#{@item_type} #{@source_id} could not be put back: another record holds one of its unique values"
        end
      end

      # The "merged" row the merge wrote for the source (a "deleted" row would have the
      # same key). The source is alive again, so no row may redirect it.
      def delete_redirects
        RecordRedirect.where(item_type: @item_type, from_id: @source_id).delete_all
      end

      # The pair is answered: these two are not the same record, so the duplicate
      # checks must not raise it again. Restore has already put the row back as it
      # was before the merge; this settles it.
      #
      # The row's final state is decided here, so anything the walk held back on it
      # (a column edited since the merge) is dropped from the report: it would
      # otherwise claim a kept value this method overwrites.
      def dismiss_pair(report)
        a, b = [@source_id, @snapshot.target_id].minmax
        pair = ::DuplicateCandidate.find_or_initialize_by(item_type: @item_type, item_a_id: a, item_b_id: b)
        pair.source = (Current.acting_via == "api") ? :agent : :human if pair.new_record?
        report["held_back"].reject! { |entry| entry["table"] == "duplicate_candidates" && entry["id"] == pair.id } if pair.persisted?
        pair.update!(
          status: :not_duplicate, resolved_at: Time.current, resolved_by_id: Current.acting_user&.id,
          resolved_via: Current.acting_via, resolution_note: @note,
          lease_token: nil, lease_expires_at: nil, claimed_by_id: nil
        )
      end

      # The two are one work merged the wrong way round: the pair goes back to the agent
      # queue, unleased, unresolved and no longer waiting for a person, so anyone (the agent that undid it, at once) can merge it
      # again in the right direction. No pair is created when the merge had none. The
      # undo's note stays on the snapshot. Like dismiss_pair, this decides the row's
      # final state, so anything the walk held back on it is dropped from the report.
      def reopen_pair(report)
        a, b = [@source_id, @snapshot.target_id].minmax
        pair = ::DuplicateCandidate.find_by(item_type: @item_type, item_a_id: a, item_b_id: b)
        return unless pair

        report["held_back"].reject! { |entry| entry["table"] == "duplicate_candidates" && entry["id"] == pair.id }
        # A pair that had gone to a person, or used up its claims, would otherwise stay out of
        # the agent queue (WorkQueue::Handover.return_to_queue resets the same two).
        pair.update!(
          status: :pending, resolved_at: nil, resolved_by_id: nil, resolved_via: nil, resolution_note: nil,
          lease_token: nil, lease_expires_at: nil, claimed_by_id: nil,
          needs_human_at: nil, needs_human_reason: nil, claims: 0
        )
      end

      def success(restored, report)
        Result.new(success?: true, data: {restored: restored, survivor: @model.find(@snapshot.target_id), report: report}, errors: [])
      end
    end
  end
end
