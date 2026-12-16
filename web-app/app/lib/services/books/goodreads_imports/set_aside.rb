# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # Gives up on pending rows without a book: they become unchecked, with
      # the reason as their detail, and the member is told that Goodreads
      # could not confirm them. Nothing is created for them. A row whose
      # edition has a book or is parked, as found under the lock, is not set
      # aside: that edition was settled meanwhile, and the row is written or
      # parked as usual. An edition that is unresolved and not waiting has no
      # such answer, so its rows are set aside.
      #
      # An edition that was waiting for its page then goes to another import
      # that is still running (and has not stopped looking up pages) and still
      # has a pending row on it, which owns
      # what the page's answer creates; with none, nothing waits for it and it
      # is released, as SettleEdition#release does. An edition that is not
      # waiting (an unresolved one, a match, a parked one, a book created
      # unverified earlier) is left exactly as it is: setting a row aside says
      # nothing about it.
      #
      # The editions are locked in id order before anything is decided, and
      # the decision is made from the locked rows, so two of these (or this
      # and a settle) never deadlock or overwrite each other. One transaction:
      # a retry after a failure starts from nothing done.
      class SetAside
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        def self.call(rows:, detail:)
          new(rows: rows, detail: detail).call
        end

        def initialize(rows:, detail:)
          @rows = rows
          @detail = detail
        end

        def call
          set_aside = []
          ActiveRecord::Base.transaction do
            candidates = @rows.pending.pluck(:id, :goodreads_edition_id)
            # Every edition the rows name, whatever its state, locked before
            # anything is decided from it.
            editions = ::Books::GoodreadsEdition.where(id: candidates.filter_map(&:last).uniq).order(:id).lock.to_a
            settled = editions.select { |edition| edition.book_id.present? || edition.parked? }.to_set(&:id)
            set_aside = candidates.reject { |_, edition_id| settled.include?(edition_id) }.map(&:first)
            ::Books::GoodreadsImportRow.pending.where(id: set_aside)
              .update_all(outcome: ::Books::GoodreadsImportRow.outcomes[:unchecked], outcome_detail: @detail, updated_at: Time.current)
            hand_over(editions.select(&:verification_pending?))
          end
          Result.new(success?: true, data: {rows: set_aside}, errors: [])
        end

        private

        # From the locked editions, in a few statements whatever their number
        # (one rejection can give up on ten thousand books in a web request):
        # the ones to hand over, a batch per import they go to, then all the
        # ones to release at once.
        def hand_over(editions)
          waiting = importers(editions.map(&:id))
          handed = Hash.new { |hash, key| hash[key] = [] }
          released = []
          editions.each do |edition|
            importing = waiting.fetch(edition.id, [])
            next if importing.include?(edition.pending_import_id)

            if importing.any?
              handed[importing.first] << edition.id
            else
              released << edition
            end
          end
          handed.each do |import_id, ids|
            ::Books::GoodreadsEdition.where(id: ids).update_all(pending_import_id: import_id, updated_at: Time.current)
          end
          release(released)
        end

        # The running imports that still have a pending row on each edition,
        # oldest first. A legacy replay import is not one: it never waits for a
        # page. A rejected import is not one: it would own a book
        # nobody is left to review. Nor is a stopped one (StopLookups): it
        # asks for nothing more and would wait on the edition for ever.
        def importers(edition_ids)
          running = ::Books::GoodreadsImport.member.in_progress.where.not(review_status: :rejected).where.not(lookups: :stopped).select(:id)
          ::Books::GoodreadsImportRow.pending.where(goodreads_edition_id: edition_ids, import_id: running)
            .distinct.order(:import_id).pluck(:goodreads_edition_id, :import_id)
            .each_with_object(Hash.new { |hash, key| hash[key] = [] }) { |(edition_id, import_id), by_edition| by_edition[edition_id] << import_id }
        end

        def release(editions)
          return if editions.empty?

          now = Time.current
          ::Books::GoodreadsEdition.where(id: editions.map(&:id))
            .update_all(verification: ::Books::GoodreadsEdition.verifications[:not_needed], pending_import_id: nil,
              lookup_requested_at: nil, lookup_after: nil, updated_at: now)
          ::MatchDecision.where(id: editions.filter_map(&:match_decision_id), needs_review: true).update_all(needs_review: false, updated_at: now)
        end
      end
    end
  end
end
