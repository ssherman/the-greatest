# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # Drives one import through its phases (Goodreads import spec §5–§7,
      # §13): parse the file, resolve every edition, wait for Goodreads where
      # an edition needs its page, write the library, complete. Every phase can
      # run again: rows are parsed once, editions resolve once, writes skip on
      # conflict.
      #
      # An import is claimed by a conditional update from queued or verifying,
      # so the job, the settle job's resume and the sweep can all ask for a run
      # and only one does it. Every later phase change is conditional too: an
      # admin who rejects or reruns a stuck import changes its status, and the
      # old run stops (:superseded) instead of writing over it. After an import
      # is set verifying, the waiting editions are checked again: a settle that
      # finished in between found nothing verifying to resume, so this run
      # carries on itself.
      #
      # A failure fails the import, if it is still in progress, with the
      # error; Postgres errors re-raise
      # after that. A member import emails the admin once it completes or
      # fails; replay imports send nothing.
      class RunImport
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)
        POSTGRES_ERRORS = [ActiveRecord::StatementInvalid, ActiveRecord::ConnectionNotEstablished].freeze
        UNREADABLE = "the uploaded file is not a readable Goodreads export"
        # Another run, or an admin's reject or rerun, holds the import now.
        Superseded = Class.new(StandardError)

        def self.call(import:, finder: nil, importer: ::DataImporters::Books::Book::Importer)
          new(import: import, finder: finder, importer: importer).call
        end

        # Queues a run for every verifying import that no longer waits on any
        # row: those naming goodreads_book_id, or all of them.
        def self.resume_waiting(goodreads_book_id: nil)
          imports = ::Books::GoodreadsImport.verifying
          if goodreads_book_id
            imports = imports.where(id: ::Books::GoodreadsImportRow.joins(:goodreads_edition)
              .where(books_goodreads_editions: {goodreads_book_id: goodreads_book_id}).select(:import_id))
          end
          imports.find_each do |import|
            next if import.waiting?

            ::Books::Goodreads::RunImportJob.perform_async(import.id)
          end
        end

        def initialize(import:, finder:, importer:)
          @import = import
          @finder = finder
          @importer = importer
        end

        def call
          resuming = @import.verifying?
          return done(:not_claimed) unless claim(from: resuming ? :verifying : :queued, to: resuming ? :resolving : :parsing)

          @import.reload
          unless resuming
            parse
            advance!(from: :parsing, to: :resolving)
          end
          ResolveImport.call(import: @import, finder: @finder, importer: @importer)
          return done(:verifying) if wait_for_goodreads

          WriteLibrary.call(import: @import)
          finish
        rescue Superseded
          done(:superseded)
        rescue => e
          fail!(e)
          raise if POSTGRES_ERRORS.any? { |klass| e.is_a?(klass) }

          done(:failed)
        end

        private

        def claim(from:, to:)
          now = Time.current
          ::Books::GoodreadsImport.where(id: @import.id, status: from)
            .update_all([
              "status = ?, started_at = COALESCE(started_at, ?), updated_at = ?",
              ::Books::GoodreadsImport.statuses[to], now, now
            ]) == 1
        end

        def parse
          parsed = ::Books::Goodreads::ExportFile.parse(@import.file.download)
          raise ArgumentError, "#{UNREADABLE}: #{parsed.errors.join("; ")}" unless parsed.success?

          ParseRows.call(import: @import, rows: parsed.data[:rows])
        end

        # Moves the import on only if this run still holds it: an admin's
        # reject or rerun of a stuck import changes its status, and this run
        # then stops rather than writing over the new state.
        def advance!(from:, to:)
          raise Superseded unless claim(from: from, to: to)

          @import.reload
        end

        # True when the import now waits in verifying for a settle to resume
        # it, or another run took it; false when this run goes on to write.
        def wait_for_goodreads
          unless waiting?
            advance!(from: :resolving, to: :writing)
            return false
          end

          advance!(from: :resolving, to: :verifying)
          return true if waiting?

          # Nothing waits any more, and a settle may have queued a resume:
          # whoever claims verifying first writes the library.
          return true unless claim(from: :verifying, to: :writing)

          @import.reload
          false
        end

        # Only rows still pending wait: one set aside (SetAside) no longer
        # holds the import, even while its edition waits for another import.
        def waiting?
          @import.waiting?
        end

        def finish
          now = Time.current
          completed = ::Books::GoodreadsImport.where(id: @import.id, status: :writing)
            .update_all(status: ::Books::GoodreadsImport.statuses[:complete], finished_at: now, error: nil, updated_at: now)
          raise Superseded unless completed == 1

          @import.reload
          notify
          auto_approve
          done(:complete)
        end

        # Publishes only the books Goodreads confirmed (Approve,
        # confirmed_only). A failure here must not undo the finished run: the
        # import stays complete and pending for an admin to approve by hand.
        def auto_approve
          return unless @import.member? && Rails.application.config.x.goodreads_imports.auto_approve

          result = Approve.call(import: @import, reviewer: nil, confirmed_only: true)
          Rails.logger.error("#{self.class.name}: auto-approval of Goodreads import #{@import.id} refused: #{result.errors.join("; ")}") unless result.success?
        rescue => e
          Rails.logger.error("#{self.class.name}: auto-approval of Goodreads import #{@import.id} failed: #{e.class}: #{e.message}")
        end

        # Only an import still in progress is failed: one an admin already
        # rejected or reran keeps the state it was given.
        def fail!(error)
          Rails.logger.error("#{self.class.name}: Goodreads import #{@import.id} failed: #{error.class}: #{error.message}")
          now = Time.current
          failed = ::Books::GoodreadsImport.where(id: @import.id, status: ::Books::GoodreadsImport::IN_PROGRESS)
            .update_all(status: ::Books::GoodreadsImport.statuses[:failed], error: "#{error.class}: #{error.message}",
              finished_at: now, updated_at: now)
          return unless failed == 1

          @import.reload
          notify
        rescue *POSTGRES_ERRORS
          nil
        end

        def notify
          AdminMailer.goodreads_import_finished(@import).deliver_later if @import.member?
        end

        def done(outcome)
          Result.new(success?: outcome != :failed, data: {outcome: outcome}, errors: [])
        end
      end
    end
  end
end
