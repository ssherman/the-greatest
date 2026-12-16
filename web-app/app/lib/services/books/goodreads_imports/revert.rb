# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # An admin's rejection of a member import (Goodreads import spec §10):
      #
      # - deletes the list items and reviews every row's `applied` names;
      # - deletes the provisional books and authors the import created that
      #   nothing else uses (ProvisionalReferences);
      # - removes identifiers it stamped onto existing books;
      # - recalculates review summaries and purges goal pages it touched.
      #
      # What it changed rather than inserted stays (R3): a reading item a read
      # row replaced, a blank date it filled. It works at any moment, whatever
      # the import is doing: one still in progress is failed as it is rejected,
      # which frees the member to upload again, ends its run as superseded
      # (RunImport) and stops every claim on it (the sweep, a delayed job, a
      # settle, Rerun). Lookups, rows and counters stay as a record. A lookup
      # or run that was creating a book at that moment can commit it after the
      # list below was read, which is why the sweep deletes again for a day
      # (RecoverImports, DeleteCreated). An approved import is rejected the
      # same way: its books are no longer provisional, so they stay.
      class Revert
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        def self.call(import:, reviewer:)
          new(import: import, reviewer: reviewer).call
        end

        def initialize(import:, reviewer:)
          @import = import
          @reviewer = reviewer
        end

        def call
          refusal = nil
          data = nil
          purge_urls = []
          book_ids = []
          ActiveRecord::Base.transaction do
            # Checked under the lock, on the reloaded row, so two admins'
            # clicks never both act. FOR NO KEY UPDATE, as RequestLookups takes
            # it: SetAside can hold an edition of this import and be handing
            # another to it, and that foreign-key check (KEY SHARE) must not
            # wait for this. It still excludes every other writer of the row:
            # a second rejection, an approval, a run's claim, a Rerun, a
            # lookup request.
            @import.lock!("FOR NO KEY UPDATE")
            refusal = refusal_reason
            next if refusal

            # The member's row lock, which WriteLibrary holds for its whole
            # write: a worker still writing commits first, so its `applied`
            # ids are read below; one that starts after sees the rejection
            # and writes nothing.
            ::User.lock.find(@import.user_id)
            purge_urls = ::Services::Books::ReadingGoals::DestructionInvalidator.for_user(user: @import.user)
            item_ids = @import.applied_ids("list_item_ids")
            review_ids = @import.applied_ids("review_id")
            book_ids = ::Review.where(id: review_ids).pluck(:reviewable_id)
            list_ids = ::UserListItem.where(id: item_ids).distinct.pluck(:user_list_id)
            deleted_items = ::UserListItem.where(id: item_ids).delete_all
            deleted_reviews = ::Review.where(id: review_ids).delete_all
            list_ids.each { |list_id| ::UserListItem.renumber(list_id) }
            ::UserList.where(id: list_ids).touch_all if list_ids.any?
            @import.rows.where("applied != '{}'::jsonb").update_all(applied: {}, updated_at: Time.current)
            deleted = DeleteCreated.call(import: @import).data
            ::Identifier.where(id: @import.records.stamped.where(record_type: "Identifier").select(:record_id)).destroy_all
            hand_over_pending_editions
            close!
            data = {deleted_items: deleted_items, deleted_reviews: deleted_reviews, deleted_book_ids: deleted[:book_ids],
                    deleted_author_ids: deleted[:author_ids]}
          end
          return Result.new(success?: false, data: {}, errors: [refusal]) if refusal

          if purge_urls.any?
            ActiveRecord.after_all_transactions_commit { ::Books::ReadingGoals::PurgeCachedPagesJob.perform_async("books", purge_urls) }
          end
          book_ids.uniq.each { |id| ::Services::Reviews::SummaryRecalculator.recalculate("Books::Book", id) }
          Result.new(success?: true, data: data, errors: [])
        end

        private

        def refusal_reason
          return "Only member imports are rejected here." unless @import.member?
          "This import is already rejected." if @import.review_rejected?
        end

        # Editions still waiting on their page go to another reader's running
        # import that waits on them, so that reader keeps the book the page
        # brings; with none they are left with no owner and settle for
        # whoever waits then, or are released, never created for this import
        # (SettleEdition). Locked in id order, as SetAside does.
        def hand_over_pending_editions
          editions = @import.pending_editions.order(:id).lock.to_a
          return if editions.empty?

          running = ::Books::GoodreadsImport.in_progress.where.not(review_status: :rejected).where.not(lookups: :stopped)
            .where.not(id: @import.id).select(:id)
          owners = ::Books::GoodreadsImportRow.pending.where(goodreads_edition_id: editions.map(&:id), import_id: running)
            .distinct.order(:import_id).pluck(:goodreads_edition_id, :import_id).reverse.to_h
          editions.group_by { |edition| owners[edition.id] }.each do |owner_id, handed|
            ::Books::GoodreadsEdition.where(id: handed.map(&:id)).update_all(pending_import_id: owner_id, updated_at: Time.current)
          end
        end

        def close!
          attributes = {review_status: :rejected, reviewed_by: @reviewer, reviewed_at: Time.current}
          attributes.merge!(status: :failed, error: "rejected while running", retry_at: nil, finished_at: Time.current) if @import.in_progress?
          @import.update!(attributes)
        end
      end
    end
  end
end
