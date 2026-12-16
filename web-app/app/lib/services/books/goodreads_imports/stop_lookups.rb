# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # Stops an import asking Goodreads for pages once it is clear Goodreads
      # does not know its file. An invented export (once an AI-made one with
      # valid ISBNs) costs a lookup in the shared line for every book, and
      # every one of them ends the same way.
      #
      # Over the import's distinct editions, an answer is a Goodreads page that
      # settled an edition: a miss (parked) or a book it confirmed (created and
      # verified). Matched editions are books we already held and say nothing
      # about Goodreads, but count against a stop: a real library with some dead
      # pages has more matches than misses. The import stops once it has
      # stop_after_answers answers, stop_miss_share of them misses, and more
      # misses than matches. Real books ahead of a joke file only delay this.
      #
      # Stopping sets aside every row still waiting on Goodreads (SetAside), so
      # the import has nothing left to wait for and completes with what it has.
      # An already stopped import has whatever started waiting since set aside
      # again, for the editions its run was still resolving. A forced import
      # (an admin's rerun of a stopped one) is never stopped again.
      #
      # It runs after every settle and every edition that starts waiting, from
      # a settle job and the import's own run at the same time, so it decides
      # under the import's lock from a fresh read, never from the caller's copy.
      # Only an import in progress and not rejected is touched: a dry run, a
      # finished import or a rejected one is not.
      class StopLookups
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)
        DETAIL = "lookups stopped: too few of this file's books are on Goodreads"

        def self.call(import:)
          new(import: import).call
        end

        def initialize(import:)
          @import = import
        end

        def call
          stopped = false
          # FOR NO KEY UPDATE, as RequestLookups takes it: SetAside handing an
          # edition to another import must not conflict with that one's lock.
          @import.with_lock("FOR NO KEY UPDATE") do
            next unless @import.in_progress? && !@import.review_rejected?

            @import.update!(lookups: :stopped) if @import.lookups_open? && enough_misses?
            if @import.lookups_stopped?
              stopped = true
              set_aside_waiting
            end
          end
          Result.new(success?: true, data: {stopped: stopped}, errors: [])
        end

        private

        def enough_misses?
          config = Rails.application.config.x.goodreads_imports
          counts = ::Books::GoodreadsEdition.where(id: @import.rows.where.not(goodreads_edition_id: nil).select(:goodreads_edition_id))
            .group(:resolution, :verification).count
          misses = counts.sum { |(resolution, _), count| (resolution == "parked") ? count : 0 }
          confirmed = counts.fetch(["created", "verified"], 0)
          matched = counts.sum { |(resolution, _), count| (resolution == "matched") ? count : 0 }
          answered = misses + confirmed
          answered >= config.stop_after_answers && misses >= config.stop_miss_share * answered && misses > matched
        end

        def set_aside_waiting
          waiting = @import.rows.awaiting_goodreads
          return unless waiting.exists?

          SetAside.call(rows: @import.rows.where(id: waiting.select(:id)), detail: DETAIL)
        end
      end
    end
  end
end
