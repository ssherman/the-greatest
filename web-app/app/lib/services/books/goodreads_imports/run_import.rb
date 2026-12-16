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
      # A failure of the run is tried again by itself, run_retry_delays after
      # the failure: the import goes back to queued with its error kept, its
      # run_failures counted and its retry_at set, and a delayed RunImportJob
      # is queued (the sweep queues a run for a queued import whose retry_at
      # has passed, so a lost job costs nothing; claiming clears retry_at, and
      # only one run claims). The fourth failure, and a file that cannot be
      # read (Unreadable) at once, fail the import, if it is still in
      # progress, with the error. Postgres errors re-raise after that. A run
      # that ends normally, complete or waiting, forgets its failures. A
      # member import emails the admin once it completes or fails for good;
      # replay imports send nothing.
      #
      # A book whose match failed does not fail the run: ResolveImport leaves
      # its row waiting, and a run that ends with such rows queues the next
      # run for the earliest retry_at and waits in verifying. That run goes
      # ahead even if other rows still wait for Goodreads, and the import goes
      # back to waiting after it.
      class RunImport
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)
        POSTGRES_ERRORS = [ActiveRecord::StatementInvalid, ActiveRecord::ConnectionNotEstablished].freeze
        UNREADABLE = "the uploaded file is not a readable Goodreads export"
        # Another run, or an admin's reject or rerun, holds the import now.
        Superseded = Class.new(StandardError)
        # A file no run can read: trying again would change nothing.
        Unreadable = Class.new(ArgumentError)

        def self.call(import:, finder: nil, importer: ::DataImporters::Books::Book::Importer)
          new(import: import, finder: finder, importer: importer).call
        end

        # Queues a run for every verifying import that no longer waits on any
        # row: those naming goodreads_book_id, or all of them. One import's
        # error is logged and does not stop the rest; Postgres errors re-raise.
        def self.resume_waiting(goodreads_book_id: nil)
          imports = ::Books::GoodreadsImport.verifying
          if goodreads_book_id
            imports = imports.where(id: ::Books::GoodreadsImportRow.joins(:goodreads_edition)
              .where(books_goodreads_editions: {goodreads_book_id: goodreads_book_id}).select(:import_id))
          end
          imports.find_each do |import|
            next if import.waiting?

            ::Books::Goodreads::RunImportJob.perform_async(import.id)
          rescue *POSTGRES_ERRORS
            raise
          rescue => e
            Rails.logger.error("#{name}: resuming Goodreads import #{import.id} failed: #{e.class}: #{e.message}")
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
          if wait_for_goodreads
            schedule_match_retry
            return done(:verifying)
          end

          WriteLibrary.call(import: @import)
          finish
        rescue Superseded
          done(:superseded)
        rescue => e
          outcome = fail!(e)
          raise if POSTGRES_ERRORS.any? { |klass| e.is_a?(klass) }

          done(outcome)
        end

        private

        # A queued import whose retry time is still ahead is not claimed: a
        # spare job (a duplicate, the sweep's) must not spend the retries of a
        # failed run in seconds. The phase claimed is the one this run holds,
        # which fail! conditions on.
        def claim(from:, to:)
          now = Time.current
          claimable = ::Books::GoodreadsImport.where(id: @import.id, status: from)
          claimable = claimable.where("retry_at IS NULL OR retry_at <= ?", now) if from == :queued
          claimed = claimable.update_all([
            "status = ?, started_at = COALESCE(started_at, ?), retry_at = NULL, updated_at = ?",
            ::Books::GoodreadsImport.statuses[to], now, now
          ]) == 1
          @phase = to if claimed
          claimed
        end

        def parse
          parsed = ::Books::Goodreads::ExportFile.parse(@import.file.download)
          raise Unreadable, "#{UNREADABLE}: #{parsed.errors.join("; ")}" unless parsed.success?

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
          forget_failures(:verifying)
          return true if waiting?

          # Nothing waits any more, and a settle may have queued a resume:
          # whoever claims verifying first writes the library.
          return true unless claim(from: :verifying, to: :writing)

          @import.reload
          false
        end

        # Queues the next run for the earliest row waiting for its match retry.
        # Redis losing it costs nothing: the sweep queues a run for a verifying
        # import with a retry that is due.
        def schedule_match_retry
          retry_at = @import.rows.awaiting_match.minimum(:retry_at)
          return if retry_at.nil?

          schedule([(retry_at - Time.current).ceil, 0].max)
        end

        def schedule(delay)
          ::Books::Goodreads::RunImportJob.perform_in(delay, @import.id)
        rescue => e
          Rails.logger.error("#{self.class.name}: could not queue the next run of Goodreads import #{@import.id}: #{e.class}: #{e.message}")
        end

        # A run that ends normally has no failures in a row any more.
        def forget_failures(status)
          ::Books::GoodreadsImport.where(id: @import.id, status: status).update_all(run_failures: 0)
        end

        # Only rows still pending wait: one set aside (SetAside) no longer
        # holds the import, even while its edition waits for another import.
        def waiting?
          @import.waiting?
        end

        def finish
          now = Time.current
          completed = ::Books::GoodreadsImport.where(id: @import.id, status: :writing)
            .update_all(status: ::Books::GoodreadsImport.statuses[:complete], finished_at: now, error: nil, retry_at: nil,
              run_failures: 0, updated_at: now)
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

        # Only an import still in the phase this run holds is touched: one an
        # admin rejected or reran, or a newer run took over, keeps the state it
        # was given. Returns the run's
        # outcome: :retry_queued, or :failed once the import is failed.
        def fail!(error)
          Rails.logger.error("#{self.class.name}: Goodreads import #{@import.id} failed: #{error.class}: #{error.message}")
          return :failed if @phase.nil?

          failures = ::Books::GoodreadsImport.where(id: @import.id, status: @phase).pick(:run_failures)
          return :failed if failures.nil?

          delay = Rails.application.config.x.goodreads_imports.run_retry_delays[failures] unless error.is_a?(Unreadable)
          delay ? queue_retry(error, failures, delay) : give_up(error, failures)
        rescue *POSTGRES_ERRORS
          :failed
        end

        def queue_retry(error, failures, delay)
          now = Time.current
          queued = ::Books::GoodreadsImport.where(id: @import.id, status: @phase, run_failures: failures)
            .update_all(status: ::Books::GoodreadsImport.statuses[:queued], run_failures: failures + 1, retry_at: now + delay,
              error: "#{error.class}: #{error.message}", updated_at: now)
          return :failed unless queued == 1

          schedule(delay)
          :retry_queued
        end

        def give_up(error, failures)
          now = Time.current
          failed = ::Books::GoodreadsImport.where(id: @import.id, status: @phase, run_failures: failures)
            .update_all(status: ::Books::GoodreadsImport.statuses[:failed], error: "#{error.class}: #{error.message}",
              retry_at: nil, finished_at: now, updated_at: now)
          return :failed unless failed == 1

          @import.reload
          notify
          :failed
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
