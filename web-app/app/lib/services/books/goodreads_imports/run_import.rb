# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # Drives one import through its phases (Goodreads import spec §5–§7,
      # §13): parse the file, resolve every edition, wait for Goodreads where
      # an edition needs its page, finish the library, complete. The library is
      # written while the import resolves (ResolveImport saves the books it
      # has settled as it goes); the writing phase saves what is left and puts
      # the lists in order (FinishLibrary). Every phase can run again: rows are
      # parsed once, editions resolve once, a save writes only what is new.
      #
      # An import is claimed by a conditional update from queued or verifying,
      # so the job, the settle job's resume and the sweep can all ask for a run
      # and only one does it. Every later phase change is conditional too: an
      # admin who rejects an import, or reruns a stuck one, changes its status, and the
      # old run stops (:superseded) instead of writing over it. After an import
      # is set verifying, the waiting editions are checked again: a settle that
      # finished in between found nothing verifying to resume, so this run
      # carries on itself.
      #
      # A failure of the run is tried again by itself, run_retry_delays after
      # the failure, and the fourth failure in a row fails the import (RunFailure,
      # which the recovery sweep uses for a run that went quiet too; claiming
      # clears retry_at, and only one run claims). A file that cannot be read
      # (Unreadable) fails at once. Postgres errors re-raise after that. A run
      # that ends normally, complete, waiting or handed back, forgets its
      # failures. A member import emails the admin once it completes or fails
      # for good; replay imports send nothing.
      #
      # Each run holds a run_number. A job carries the number the import had
      # when it was pushed (RunImportJob); a claim from queued or verifying
      # needs the import still to have that number and adds one, and every later
      # change of the import's status the run makes is conditional on the new
      # number as well as the phase. So of several jobs for one import only one claims, and a run
      # whose import was taken away (Rerun, the sweep's recovery of a quiet
      # run, both of which add one) cannot move the import on, queue a run or
      # send the email when it wakes. It may still finish the edition it was
      # on (link or create a confirmed book, count a failed match, rewrite the
      # counters, ask for lookups), which is safe to repeat. A run that gives the import up itself
      # (hand-back, retry, waiting in verifying) leaves the number as it is and
      # queues the next run with it. A revert ends an in-progress import
      # (failed), which no claim takes, so it needs no number.
      #
      # A run works for run_slice, then hands the import back: a large export
      # is thousands of books at about ten seconds each, and one import would
      # hold a worker for days while every other waits. The import goes from
      # resolving to queued with a retry_at of now, a RunImportJob is queued,
      # and the queue's order lets other imports go first; if that push is
      # lost the sweep finds the import by its retry_at. The next run reads
      # nothing again: rows_count, which ParseRows sets last, says an earlier
      # run finished parsing, and a run that died halfway through parsing
      # leaves it unset and parses again (rows already written are skipped).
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
        SAVE_ROUNDS = 5
        # Another run, or an admin's reject or rerun, holds the import now.
        Superseded = Class.new(StandardError)
        # A file no run can read: trying again would change nothing.
        Unreadable = Class.new(ArgumentError)

        def self.call(import:, finder: nil, importer: ::DataImporters::Books::Book::Importer, run_number: nil)
          new(import: import, finder: finder, importer: importer, run_number: run_number).call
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

            ::Books::Goodreads::RunImportJob.push(import.id, run_number: import.run_number)
          rescue *POSTGRES_ERRORS
            raise
          rescue => e
            Rails.logger.error("#{name}: resuming Goodreads import #{import.id} failed: #{e.class}: #{e.message}")
          end
        end

        # The number this run holds once it has claimed the import, nil before:
        # RunImportJob reads it after a shutdown to hand the import back.
        attr_reader :held_number

        def initialize(import:, finder: nil, importer: ::DataImporters::Books::Book::Importer, run_number: nil)
          @import = import
          @finder = finder
          @importer = importer
          @run_number = run_number
        end

        def call
          resuming = @import.verifying?
          return done(:not_claimed) unless take(from: resuming ? :verifying : :queued, to: resuming ? :resolving : :parsing)

          @import.reload
          unless resuming
            parse unless @import.rows_count.positive?
            advance!(from: :parsing, to: :resolving)
          end
          resolved = ResolveImport.call(import: @import, finder: @finder, importer: @importer, deadline: @deadline)
          return hand_back unless resolved.data[:finished]

          if wait_for_goodreads
            schedule_match_retry
            return done(:verifying)
          end

          save_library
          finish
        rescue Superseded
          done(:superseded)
        rescue => e
          outcome = fail!(e)
          raise if POSTGRES_ERRORS.any? { |klass| e.is_a?(klass) }

          done(outcome)
        end

        private

        # Saves what ResolveImport has not saved yet, then finishes the
        # library. A row can settle between the last save and the finish:
        # FinishLibrary then changes nothing and says so, and the save is run
        # again. A run that lost the import stops; one whose rows keep settling
        # that long has something wrong, and fails (and is retried) rather
        # than spinning.
        def save_library
          SAVE_ROUNDS.times do
            SaveSettled.call(import: @import, heartbeat: true)
            return if FinishLibrary.call(import: @import).data[:finished]

            raise Superseded unless ::Books::GoodreadsImport.where(id: @import.id, run_number: @held_number).exists?
          end
          raise "the library was not finished after #{SAVE_ROUNDS} saves: rows kept settling"
        end

        # Takes the import from the queue or from waiting: only with the number
        # the job carries (the import's own now, for a job with none), and the
        # run then holds the number after it. A queued import whose retry time
        # is still ahead is not taken: a spare job (a duplicate, the sweep's)
        # must not spend the retries of a failed run in seconds. The phase
        # claimed is the one this run holds, which the run's later changes
        # condition on.
        def take(from:, to:)
          number = @run_number || ::Books::GoodreadsImport.where(id: @import.id).pick(:run_number)
          return false if number.nil?

          now = Time.current
          claimable = ::Books::GoodreadsImport.where(id: @import.id, status: from, run_number: number)
          claimable = claimable.where("retry_at IS NULL OR retry_at <= ?", now) if from == :queued
          claimed = claimable.update_all([
            "status = ?, started_at = COALESCE(started_at, ?), retry_at = NULL, run_number = ?, updated_at = ?",
            ::Books::GoodreadsImport.statuses[to], now, number + 1, now
          ]) == 1
          return false unless claimed

          @phase = to
          @held_number = number + 1
          @deadline ||= now + Rails.application.config.x.goodreads_imports.run_slice
          true
        end

        # A change of phase by the run that holds the import: conditional on
        # the phase and on the number, so a run that lost the import changes
        # nothing.
        def claim(from:, to:)
          now = Time.current
          claimed = ::Books::GoodreadsImport.where(id: @import.id, status: from, run_number: @held_number)
            .update_all(status: ::Books::GoodreadsImport.statuses[to], retry_at: nil, updated_at: now) == 1
          @phase = to if claimed
          claimed
        end

        def parse
          parsed = ::Books::Goodreads::ExportFile.parse(@import.file.download)
          raise Unreadable, "#{UNREADABLE}: #{parsed.errors.join("; ")}" unless parsed.success?

          ParseRows.call(import: @import, rows: parsed.data[:rows])
        end

        # Moves the import on only if this run still holds it: an admin's
        # reject of an import, or rerun of a stuck one, changes its status, and this run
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

        # The slice is over with editions left: the import goes back to queued,
        # due at once, and its next run is queued. A failed push is only
        # logged: the sweep queues a run for a queued import whose retry_at has
        # passed. No failure counted: the run did not fail.
        def hand_back
          now = Time.current
          handed = ::Books::GoodreadsImport.where(id: @import.id, status: :resolving, run_number: @held_number)
            .update_all(status: ::Books::GoodreadsImport.statuses[:queued], retry_at: now, run_failures: 0, updated_at: now)
          raise Superseded unless handed == 1

          begin
            ::Books::Goodreads::RunImportJob.push(@import.id, run_number: @held_number)
          rescue => e
            Rails.logger.error("#{self.class.name}: could not queue the next run of Goodreads import #{@import.id}: #{e.class}: #{e.message}")
          end
          done(:handed_back)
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
          ::Books::Goodreads::RunImportJob.push(@import.id, run_number: @held_number, delay: delay)
        rescue => e
          Rails.logger.error("#{self.class.name}: could not queue the next run of Goodreads import #{@import.id}: #{e.class}: #{e.message}")
        end

        # A run that ends normally has no failures in a row any more.
        def forget_failures(status)
          ::Books::GoodreadsImport.where(id: @import.id, status: status, run_number: @held_number).update_all(run_failures: 0)
        end

        # Only rows still pending wait: one set aside (SetAside) no longer
        # holds the import, even while its edition waits for another import.
        def waiting?
          @import.waiting?
        end

        def finish
          now = Time.current
          completed = ::Books::GoodreadsImport.where(id: @import.id, status: :writing, run_number: @held_number)
            .update_all(status: ::Books::GoodreadsImport.statuses[:complete], finished_at: now, error: nil, retry_at: nil,
              run_failures: 0, updated_at: now)
          raise Superseded unless completed == 1

          @import.reload
          # Approval first: it publishes books and must not depend on the
          # email going out (a queue error, or a shutdown, after `complete`
          # is saved ends the run there, and nothing runs approval later).
          auto_approve
          EmailReader.call(import: @import)
          notify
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

        # Only an import still in the phase this run holds is touched (RunFailure):
        # one an admin rejected or reran, or a newer run took over, keeps the
        # state it was given. Returns the run's outcome: :retry_queued, or
        # :failed once the import is failed or has moved on.
        def fail!(error)
          Rails.logger.error("#{self.class.name}: Goodreads import #{@import.id} failed: #{error.class}: #{error.message}")
          return :failed if @phase.nil?

          RunFailure.call(import_id: @import.id, status: @phase, run_number: @held_number, message: "#{error.class}: #{error.message}",
            retryable: !error.is_a?(Unreadable)) || :failed
        rescue *POSTGRES_ERRORS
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
