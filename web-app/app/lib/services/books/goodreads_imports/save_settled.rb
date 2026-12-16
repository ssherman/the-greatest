# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # Saves every book an import has settled so far to the member's library,
      # a batch at a time (save_books), until a call takes none. Each batch is
      # its own transaction (WriteLibrary), so a restart loses at most the
      # batch in hand and nothing saved before it. An error is the caller's
      # to handle: the run takes its retries, and the next save picks up
      # where this one stopped.
      #
      # The run's own saves pass heartbeat: true, which touches the import
      # after each batch that took books: the recovery sweep reads updated_at
      # as the run's sign of life (RecoverImports), and a long save is a run
      # at work. A settle job calls this too and must not pass it, or it would
      # make a dead run look alive.
      #
      # A call that takes books turns their pending rows into saved or skipped
      # ones, so the number of saved rows (applied or skipped) must have risen
      # after it. The pending count would not do: parsing and an admin's rerun
      # can raise it while a save is running, and a guard that fired on that
      # would fail a good save. One that reports books and saves none has
      # something wrong with it, and is raised at its first repeat rather than
      # left to spin.
      #
      # for_goodreads_id is the settle job's way in (a page arrived, so the
      # books waiting on it are settled): it saves each member import that has
      # a row on that id and could use it. If that save fails for an import,
      # the sweep tries again for a verifying one (RecoverImports); any other
      # import is in a run that saves what is still unsaved as it goes and
      # once more at its end.
      class SaveSettled
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        # The errors another try can cure: a lost connection, a cancelled or
        # timed-out query, a lock wait that ran out, a deadlock or a
        # serialization failure. Any other Postgres error from a save is that
        # import's own data (a date the database cannot hold, say), which
        # would fail the same way every time.
        CURABLE_ERRORS = [ActiveRecord::ConnectionNotEstablished, ActiveRecord::QueryAborted, ActiveRecord::LockWaitTimeout,
          ActiveRecord::TransactionRollbackError].freeze

        def self.call(import:, heartbeat: false)
          new(import: import, heartbeat: heartbeat).call
        end

        # Every member import in progress, not rejected, with a pending row on
        # an edition of this Goodreads id that now has a book or is parked.
        # An import still parsing is left to its run, whose first save takes
        # its rows. No heartbeat: the sweep reads updated_at as the sign of
        # life of the import's run.
        def self.for_goodreads_id(goodreads_book_id)
          editions = ::Books::GoodreadsEdition.where(goodreads_book_id: goodreads_book_id)
          save_each(::Books::GoodreadsImport.member.in_progress.where.not(status: :parsing), editions)
        end

        # The sweep's step: only verifying imports, and only those with a
        # settled pending row, found in one query so a sweep with nothing to
        # save does not lock every waiting import and its member.
        def self.for_verifying_imports
          save_each(::Books::GoodreadsImport.member.verifying, ::Books::GoodreadsEdition.all)
        end

        # One import's error is logged with its id and never stops the others
        # or the caller's own next step, since a poisoned import would
        # otherwise stop every other import every time. Only an error another
        # try can cure re-raises (CURABLE_ERRORS).
        def self.save_each(imports, editions)
          parked = ::Books::GoodreadsEdition.resolutions.fetch(:parked)
          settled = editions.where.not(book_id: nil).or(editions.where(resolution: parked)).select(:id)
          rows = ::Books::GoodreadsImportRow.pending.where(goodreads_edition_id: settled).select(:import_id)
          imports.where.not(review_status: :rejected).where(id: rows).find_each do |import|
            call(import: import)
          rescue *CURABLE_ERRORS
            raise
          rescue => e
            Rails.logger.error("#{name}: saving the settled books of import #{import.id} failed: #{e.class}: #{e.message}")
          end
        end
        private_class_method :save_each

        def initialize(import:, heartbeat: false)
          @import = import
          @heartbeat = heartbeat
        end

        def call
          limit = Rails.application.config.x.goodreads_imports.save_books
          total = 0
          saved = saved_rows
          loop do
            taken = WriteLibrary.call(import: @import, limit: limit).data[:books].to_i
            break if taken.zero?

            now = saved_rows
            raise "the library save took #{taken} books and saved no more rows than before (#{now})" if now <= saved

            saved = now
            total += taken
            @import.touch if @heartbeat
          end
          Result.new(success?: true, data: {books: total}, errors: [])
        end

        private

        def saved_rows
          @import.rows.where(outcome: [:applied, :skipped]).count
        end
      end
    end
  end
end
