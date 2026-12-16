# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # Runs a failed, stuck or stopped member import again (Goodreads import
      # spec §10, "Retry"; §13). Rows that failed after parsing and wrote
      # nothing, and rows set aside as unchecked, go back to pending, with
      # their errors, retry times and failure counts cleared, so the run
      # resolves and writes them; rows that never parsed stay failed. The run
      # continues from where the import stopped.
      #
      # An import whose lookups were stopped (StopLookups), complete or not, is
      # run again as forced, since a rerun means "look them up anyway": every
      # book is looked up, without the stop rule, and the import is reviewed
      # afresh, so its confirmed books are approved at the end as for any
      # import. Whether an import can be rerun is the
      # model's (rerunnable?), which the admin page's button uses too.
      class Rerun
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        def self.call(import:)
          new(import: import).call
        end

        def initialize(import:)
          @import = import
        end

        def call
          return refuse("Only member imports are rerun here.") unless @import.member?

          refusal = nil
          ActiveRecord::Base.transaction do
            # Asked under the lock, on the reloaded row: a run that claimed
            # the import since it was loaded has made it neither failed nor
            # stuck, and taking it from that run would leave it running with
            # a number nobody holds. FOR NO KEY UPDATE, as Revert and
            # RequestLookups take it.
            @import.lock!("FOR NO KEY UPDATE")
            refusal = refusal_reason
            next if refusal

            @import.rows.where(outcome: :unchecked).or(@import.rows.failed.where.not(goodreads_edition_id: nil).where("applied = '{}'::jsonb"))
              .update_all(outcome: ::Books::GoodreadsImportRow.outcomes[:pending], outcome_detail: nil, error: nil, retry_at: nil,
                lookup_failures: 0, match_failures: 0, updated_at: Time.current)
            @import.assign_attributes(forced_attributes) if @import.lookups_stopped?
            # What makes an import stuck is a quiet updated_at, so it is set
            # here even when nothing else changes (a queued import that never
            # started): otherwise it would still be stuck once queued again.
            # started_at restarts with the new run.
            @import.update!(status: :queued, error: nil, retry_at: nil, run_failures: 0, started_at: nil, finished_at: nil,
              updated_at: Time.current)
            # A run still holding the import (a stuck one) is taken from it.
            ::Books::GoodreadsImport.where(id: @import.id).update_all("run_number = run_number + 1")
          end
          return refuse(refusal) if refusal

          ::Books::Goodreads::RunImportJob.push(@import.id)
          Result.new(success?: true, data: {import: @import}, errors: [])
        rescue ActiveRecord::RecordNotUnique
          refuse("The member has another import in progress.")
        end

        private

        def refusal_reason
          return "A rejected import is not rerun." if @import.review_rejected?

          "Only a failed, stuck or stopped import can be rerun." unless @import.rerunnable?
        end

        def forced_attributes
          {lookups: :forced, review_status: :pending, reviewed_by: nil, reviewed_at: nil}
        end

        def refuse(message)
          Result.new(success?: false, data: {}, errors: [message])
        end
      end
    end
  end
end
