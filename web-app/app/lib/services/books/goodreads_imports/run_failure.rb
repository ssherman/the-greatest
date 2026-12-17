# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # What one failed run of an import comes to: the same for a run that
      # raised (RunImport) and for one that went quiet and was taken back by
      # the sweep (RecoverImports), because a file that kills its worker every
      # time would otherwise be tried for ever and its reader could never
      # upload again. The import goes back to queued with the error kept, its
      # run_failures counted and its retry_at set run_retry_delays after the
      # failure, and a delayed RunImportJob is queued (a lost one costs
      # nothing: the sweep queues a run once retry_at has passed). The fourth
      # failure in a row, and any failure that cannot be helped by trying
      # again (retryable: false), fail the import with the error and email the
      # admin.
      #
      # Only an import still in the status and run_number the failed run held is
      # touched (and, for the sweep, with the updated_at it was seen with): one
      # an admin rejected or reran, or a newer run took, keeps what it was
      # given. A run reports its own failure and leaves the number as it is;
      # the sweep takes the import from a run that went quiet (takes_over), so
      # the number goes up and that run, if it wakes, can change nothing.
      # Returns :retry_queued, :failed, or nil when the import had moved on.
      # Postgres errors re-raise.
      class RunFailure
        def self.call(import_id:, status:, run_number:, message:, retryable: true, seen_updated_at: nil, takes_over: false)
          new(import_id: import_id, status: status, run_number: run_number, message: message, retryable: retryable,
            seen_updated_at: seen_updated_at, takes_over: takes_over).call
        end

        def initialize(import_id:, status:, run_number:, message:, retryable:, seen_updated_at:, takes_over:)
          @import_id = import_id
          @status = status
          @run_number = run_number
          @next_number = takes_over ? run_number + 1 : run_number
          @message = message
          @retryable = retryable
          @seen_updated_at = seen_updated_at
        end

        def call
          failures = held.pick(:run_failures)
          return if failures.nil?

          delay = Rails.application.config.x.goodreads_imports.run_retry_delays[failures] if @retryable
          delay ? queue_retry(failures, delay) : give_up(failures)
        end

        private

        def held
          held = ::Books::GoodreadsImport.where(id: @import_id, status: @status, run_number: @run_number)
          @seen_updated_at ? held.where(updated_at: @seen_updated_at) : held
        end

        def queue_retry(failures, delay)
          now = Time.current
          queued = held.where(run_failures: failures)
            .update_all(status: ::Books::GoodreadsImport.statuses[:queued], run_failures: failures + 1, retry_at: now + delay, run_number: @next_number,
              error: @message, updated_at: now)
          return unless queued == 1

          begin
            ::Books::Goodreads::RunImportJob.push(@import_id, run_number: @next_number, delay: delay)
          rescue => e
            Rails.logger.error("#{self.class.name}: could not queue the next run of Goodreads import #{@import_id}: #{e.class}: #{e.message}")
          end
          :retry_queued
        end

        def give_up(failures)
          now = Time.current
          failed = held.where(run_failures: failures)
            .update_all(status: ::Books::GoodreadsImport.statuses[:failed], error: @message, retry_at: nil, finished_at: now,
              run_number: @next_number, updated_at: now)
          return unless failed == 1

          import = ::Books::GoodreadsImport.find(@import_id)
          EmailReader.call(import: import)
          AdminMailer.goodreads_import_finished(import).deliver_later if import.member?
          :failed
        end
      end
    end
  end
end
