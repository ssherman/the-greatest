# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # Resolves one Goodreads edition (Goodreads import spec §5):
      #
      # 1. Cache: an edition already resolved to a book that still exists (or
      #    parked) is reused, and one waiting for its Goodreads page is left to
      #    wait. The merger moves editions, so merges are followed; a deleted
      #    book nullifies book_id and the edition is resolved again.
      # 2. Finder: the full books finder, with the edition as its subject and
      #    the series and other credited names as AI context.
      # 3. Outcome: a match links (the finder flags medium, low and fallback
      #    decisions). No match goes to Goodreads verification (spec §6): with
      #    the edition's page already fetched, SettleEdition creates or parks
      #    at once; otherwise the edition waits (verification: pending). It asks
      #    Goodreads for nothing itself: RequestLookups gives each import its
      #    turns in the shared line. An AI "none of these" goes the same way and is
      #    flagged only when the finder flagged it (medium or low
      #    confidence); nothing ever falls back to the top search hit. A failed AI call
      #    (the finder's fallback decision) is not an answer: it raises, and
      #    the edition waits for the next run instead of creating a duplicate
      #    of a book the AI never got to judge.
      #
      # A decision that does not end up as the edition's (the run failed, or
      # another import resolved the edition first) is taken out of the review
      # queue, so a retry never leaves an orphan flag behind.
      #
      # Every AI call is counted on the import. Nothing caps them.
      class ResolveEdition
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)
        MatchingFailed = Class.new(StandardError)
        POSTGRES_ERRORS = [ActiveRecord::StatementInvalid, ActiveRecord::ConnectionNotEstablished].freeze

        def self.call(edition:, import:, finder: nil, importer: ::DataImporters::Books::Book::Importer)
          new(edition: edition, import: import, finder: finder, importer: importer).call
        end

        def initialize(edition:, import:, finder:, importer:)
          @edition = edition
          @import = import
          @finder = finder || ::DataImporters::Books::Book::Finder.new
          @importer = importer
        end

        def call
          return done(:cached) if settled?
          return done(:pending) if @edition.verification_pending?

          match = @finder.call(query: EditionQuery.call(@edition), subject: @edition)
          count_ai_calls(match)
          outcome = resolve(match)
          supersede_unused(match.decision)
          done(outcome)
        rescue *POSTGRES_ERRORS
          raise
        rescue
          supersede(match&.decision)
          raise
        end

        private

        def resolve(match)
          return link(match) if match.matched?
          if match.decided_by == :fallback
            raise MatchingFailed, "matching failed for Goodreads edition #{@edition.id}: #{match.reason}"
          end

          page = ::Books::GoodreadsPage.authoritative.find_by(goodreads_book_id: @edition.goodreads_book_id)
          if page
            return SettleEdition.call(edition: @edition, page: page, match: match, import: @import, importer: @importer).data[:outcome]
          end

          await_verification(match)
        end

        # Under the signature lock CreateBook takes, from the edition as it is
        # now: this run loaded it when its slice began, and another import may
        # have settled it, or sent it to wait, since. A settled one is left as
        # it is. One that waited is no longer waiting, so every mark of the
        # wait goes with it (the copy this run holds may not have known it
        # waited, and an unchanged attribute is not written), and the imports
        # that waited on it are woken: nothing else would tell them.
        def link(match)
          was_waiting = false
          outcome = ActiveRecord::Base.transaction(requires_new: true) do
            CreateBook.lock(@edition)
            @edition.reload
            next :cached if settled?

            was_waiting = @edition.verification_pending?
            @edition.update!(book: match.record, resolution: :matched, verification: :not_needed,
              match_decision: match.decision, resolved_at: Time.current, pending_import: nil,
              lookup_requested_at: nil, lookup_after: nil)
            :matched
          end
          if was_waiting
            goodreads_book_id = @edition.goodreads_book_id
            ActiveRecord.after_all_transactions_commit { RunImport.resume_waiting(goodreads_book_id: goodreads_book_id) }
          end
          outcome
        end

        # Under the signature lock CreateBook takes, so an edition another
        # import resolved or sent to Goodreads while this one ran the finder
        # is left as that import left it.
        def await_verification(match)
          ActiveRecord::Base.transaction(requires_new: true) do
            CreateBook.lock(@edition)
            @edition.reload
            next :pending if @edition.verification_pending?
            next :cached if settled?

            # Not in the line yet, whatever an earlier wait left behind.
            @edition.update!(verification: :pending, match_decision: match.decision, pending_import: @import,
              lookup_requested_at: nil, lookup_after: nil)
            :pending
          end
        end

        def supersede(decision)
          decision.update!(needs_review: false) if decision&.needs_review?
        end

        # Every flagged decision about this edition up to this run's own,
        # except the one the edition now holds: this run's if it went unused,
        # and any a crashed earlier run left behind (a killed worker never
        # reaches the rescue). Later ids belong to another import still
        # resolving the same edition, and are its to settle.
        def supersede_unused(decision)
          return if decision.nil?

          ::MatchDecision.needing_review.where(subject: @edition).where(id: ..decision.id)
            .where.not(id: @edition.match_decision_id).update_all(needs_review: false, updated_at: Time.current)
        end

        def settled?
          @edition.resolved_at.present? && (@edition.book_id.present? || @edition.parked?)
        end

        # The finder reports its own count; a match that carries none (a stubbed
        # finder) is counted as it always was.
        def count_ai_calls(match)
          calls = if match.ai_calls.positive?
            match.ai_calls
          else
            (ai_call?(match.decision) ? 1 : 0)
          end
          @import.increment!(:ai_calls_count, calls) if calls.positive?
        end

        # A fallback decision only comes from an AI call that failed, which
        # was still a call.
        def ai_call?(decision)
          decision.present? && (decision.ai_chat_id.present? || decision.decided_by_ai? || decision.decided_by_fallback?)
        end

        def done(outcome)
          Result.new(success?: true, data: {edition: @edition, outcome: outcome}, errors: [])
        end
      end
    end
  end
end
