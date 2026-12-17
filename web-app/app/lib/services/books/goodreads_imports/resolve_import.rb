# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # Resolves every edition an import's rows name, once each, then sets
      # the import's counters from what is now true (Goodreads import spec §5,
      # §13). Safe to run again: resolved editions are reused, and the
      # counters are recomputed rather than incremented, so a retry neither
      # double-counts nor loses anything. ai_calls_count is the exception: it
      # counts calls as they happen (ResolveEdition).
      #
      # One failing edition never stops the import: its rows carry the error,
      # count a failed match and wait match_retry_delays for another try (the
      # run that follows, RunImport, is queued for the earliest one). The edition stays
      # unresolved; a later try that works clears the error and the wait. A
      # row that fails a fourth time is set aside as could not be matched,
      # keeping its error. Only editions a pending row still wants, whose
      # time has come, are tried: a settled one needs nothing, one waiting for
      # Goodreads is not the matcher's, and a row waiting for its retry is not
      # tried early. Postgres errors re-raise.
      #
      # A deadline keeps one import from holding a worker for days (a large
      # export is thousands of books at about ten seconds each): once it has
      # passed after an edition, the run stops with data[:finished] false and
      # editions left, and RunImport hands the import back to the queue. The
      # deadline is only looked at after an edition, so every run resolves at
      # least one and the import always moves; one that passes on the last
      # edition is finished. DryRun gives none and resolves everything.
      #
      # The books it settles reach the member's lists as it goes (SaveSettled):
      # before the first edition (a returning member's file may be matched
      # already), after an edition once save_after_editions have been resolved
      # or save_after seconds have passed since the last save, and once when
      # the loop ends, whether it finished, its slice was over or the import
      # was rejected (saving then refuses by itself). An error while saving is
      # the run's, not an edition's: it leaves here, and RunImport's retries
      # take it. Nothing saved earlier is lost.
      #
      # Asking Goodreads to stop or to look up pages is a step on the side:
      # an error there is logged and never fails the edition or the import
      # (the recovery sweep asks again). Postgres errors re-raise.
      class ResolveImport
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)
        POSTGRES_ERRORS = [ActiveRecord::StatementInvalid, ActiveRecord::ConnectionNotEstablished].freeze
        MATCH_DETAIL = "could not be matched"

        def self.call(import:, finder: nil, importer: ::DataImporters::Books::Book::Importer, deadline: nil)
          new(import: import, finder: finder, importer: importer, deadline: deadline).call
        end

        def initialize(import:, finder:, importer:, deadline: nil)
          @import = import
          @deadline = deadline
          @finder = finder || ::DataImporters::Books::Book::Finder.new
          @importer = importer
        end

        def call
          outcomes = Hash.new(0)
          finished = true
          editions = ::Books::GoodreadsEdition.where(id: resolvable_edition_ids).order(:id).to_a
          save_settled
          editions.each_with_index do |edition, index|
            # An admin rejected the import while it ran: nothing more is
            # created on its behalf, and nothing is left to hand back for.
            break if rejected?
            # Nothing waits on this edition any more (a stop or a settle job
            # set its rows aside meanwhile): resolving it would only send it
            # back to wait.
            next unless rows_for(edition).pending.exists?

            outcome = resolve(edition)
            outcomes[outcome] += 1
            # Stop asking before the next lookups, if this answer shows
            # Goodreads does not know the file.
            stop_or_ask(outcome)
            # The recovery sweep reads updated_at as this run's heartbeat
            # (RecoverImports): a failed edition is progress too.
            @import.touch
            @resolved_since_save += 1
            save_settled if save_due?
            if @deadline && Time.current >= @deadline && index < editions.size - 1
              finished = false
              break
            end
          end
          recount
          save_settled
          Result.new(success?: true, data: {import: @import, outcomes: outcomes, finished: finished}, errors: [])
        end

        private

        # Outside the per-edition rescue in #resolve on purpose: a failed save
        # is not a failed match. The counters are set before the error leaves
        # (the books this run created are real, and the admin's email and
        # pages show the counts), and an error in that does not replace the
        # save's own.
        def save_settled
          SaveSettled.call(import: @import, heartbeat: true)
          @saved_at = Time.current
          @resolved_since_save = 0
        rescue => e
          begin
            recount
          rescue => recount_error
            Rails.logger.error("#{self.class.name}: counting after a failed save of import #{@import.id} failed: #{recount_error.class}: #{recount_error.message}")
          end
          raise e
        end

        def save_due?
          settings = Rails.application.config.x.goodreads_imports
          @resolved_since_save >= settings.save_after_editions || Time.current - @saved_at >= settings.save_after
        end

        def rejected?
          ::Books::GoodreadsImport.where(id: @import.id).review_rejected.exists?
        end

        def edition_ids
          @edition_ids ||= @import.rows.where.not(goodreads_edition_id: nil).distinct.pluck(:goodreads_edition_id)
        end

        # Only editions a pending row still waits on, and whose retry time (if
        # it has one) has come: a row set aside (SetAside) is finished, and
        # resolving its edition again would send it back to wait for the same
        # Goodreads answer. An edition already settled, or waiting for its
        # page, has nothing for the matcher to do.
        def resolvable_edition_ids
          due = @import.rows.pending.where.not(goodreads_edition_id: nil).where("retry_at IS NULL OR retry_at <= ?", Time.current)
          ::Books::GoodreadsEdition.where(id: due.select(:goodreads_edition_id)).unsettled.where.not(verification: :pending).pluck(:id)
        end

        def resolve(edition)
          result = ResolveEdition.call(edition: edition, import: @import, finder: @finder, importer: @importer)
          rows_for(edition).where("error IS NOT NULL OR retry_at IS NOT NULL").update_all(error: nil, retry_at: nil)
          result.data[:outcome]
        rescue *POSTGRES_ERRORS
          raise
        rescue => e
          Rails.logger.error("#{self.class.name}: Goodreads edition #{edition.id} failed: #{e.class}: #{e.message}")
          fail_match(edition, "resolution failed: #{e.class}: #{e.message}")
          :failed
        end

        # Counts the failed match on every pending row of this import that
        # names the edition and gives each its wait, or sets it aside on the
        # last failure. Row by row group, since rows of one edition normally
        # share a count but need not. The row update commits before SetAside
        # locks the editions, so the two never hold row and edition locks in
        # the opposite order to NoUsableAnswer; a crash in between leaves a
        # pending row with no wait, which the next run tries again.
        def fail_match(edition, error)
          delays = Rails.application.config.x.goodreads_imports.match_retry_delays
          rows = rows_for(edition).pending
          now = Time.current
          rows.pluck(:id, :match_failures).group_by(&:last).each do |failures, group|
            wait = delays[failures]
            ::Books::GoodreadsImportRow.where(id: group.map(&:first)).update_all(
              error: error, match_failures: failures + 1, retry_at: wait && now + wait, updated_at: now
            )
          end
          SetAside.call(rows: rows.where("match_failures > ?", delays.size), detail: MATCH_DETAIL)
        end

        # After an edition that waits or is parked, the stop rule runs: each
        # is an answer or a wait that may show Goodreads does not know this
        # file. Each that starts waiting may fill a free place in the import's
        # share of the line.
        def stop_or_ask(outcome)
          return unless %i[pending parked].include?(outcome)

          aside { StopLookups.call(import: @import) }
          aside { RequestLookups.call(import: @import) } if outcome == :pending
        end

        def aside
          yield
        rescue *POSTGRES_ERRORS
          raise
        rescue => e
          Rails.logger.error("#{self.class.name}: asking Goodreads for import #{@import.id} failed: #{e.class}: #{e.message}")
        end

        def rows_for(edition)
          @import.rows.where(goodreads_edition_id: edition.id)
        end

        # created: books this import made that still exist and that its
        # editions still link to; a created book later merged into another, or
        # deleted and made again, counts once as what it is now. matched: every
        # other linked edition, including books another import created.
        # flagged: linked decisions still waiting for review.
        def recount
          editions = ::Books::GoodreadsEdition.where(id: edition_ids)
          created_book_ids = ::Books::Book
            .where(id: @import.records.created.where(record_type: "Books::Book").select(:record_id))
            .where(id: editions.select(:book_id))
            .pluck(:id)
          @import.update!(
            created_count: created_book_ids.size,
            matched_count: editions.where.not(book_id: nil).where.not(book_id: created_book_ids).count,
            parked_count: editions.parked.count,
            flagged_count: editions.joins(:match_decision).merge(::MatchDecision.needing_review).count
          )
        end
      end
    end
  end
end
