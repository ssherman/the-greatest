# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # Settles an edition the finder could not match, by its Goodreads page
      # (Goodreads import spec §5 "Outcome", §6):
      #
      # - a page that backs the edition: a provisional book is created with
      #   the page's title and authors, verified;
      # - a page that says the id does not exist, or names another book: the
      #   edition is parked, with its waiting rows, and nothing is created;
      # - no page (the fetcher is down, Goodreads blocked us, the day's cap is
      #   spent): nothing is created and the edition keeps waiting. A file
      #   alone is no proof the book exists, and an invented export once
      #   polluted the catalogue. Asking again, and giving up after a few
      #   failed days, is NoUsableAnswer's.
      #
      # An edition created unverified before this (older imports) is checked
      # instead: the page sets its verification and the book is left alone. A not-found or
      # mismatched provisional book is the admin page's to act on.
      #
      # ResolveEdition calls this at once when the page is cached, with the
      # finder's live match. Books::Goodreads::SettleEditionsJob calls it after
      # a fetch, and the match is rebuilt from the decision the edition kept:
      # the finder never runs twice. The import that waited owns what is
      # created; if it is gone, the latest import with a pending row on the
      # edition does; with none, nothing waits for the edition and it is
      # released.
      class SettleEdition
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)
        PARKED_DETAIL = {not_found: "not found on Goodreads", mismatch: "does not match its Goodreads page"}.freeze

        def self.call(edition:, page:, match: nil, import: nil, importer: ::DataImporters::Books::Book::Importer)
          new(edition: edition, page: page, match: match, import: import, importer: importer).call
        end

        def initialize(edition:, page:, match:, import:, importer:)
          @edition = edition
          @page = page
          @match = match
          @import = import
          @importer = importer
        end

        def call
          # A settle job read the edition before it got here, and an import
          # may have given up on it, or another settle finished it, meanwhile.
          # With an import named the caller is mid-resolution and holds the
          # edition it just changed.
          @edition.reload if @import.nil?
          return recheck if @edition.created? && @edition.verification_unverified? && @edition.book_id.present?
          return settled_already if settled?

          # No longer waiting (every import gave up on it and it was
          # released): there is nothing for this page to settle, and nobody to
          # own what it would create.
          return done(:released) if @import.nil? && !@edition.verification_pending?

          import = @import || owning_import
          return release if import.nil?

          # Nothing is created without a page: a file alone is no proof the
          # book exists. The edition keeps waiting and is asked for again.
          return done(:waiting) if @page.nil?

          verdict = ::Books::Goodreads::Agreement.call(edition: @edition, page: @page)
          if verdict.outcome == :verified
            create(import, page: @page, author_names: verdict.author_names)
          else
            park(verdict.outcome)
          end
        end

        private

        def recheck
          return done(:unchanged) if @page.nil?

          @edition.update!(verification: ::Books::Goodreads::Agreement.call(edition: @edition, page: @page).outcome)
          done(:rechecked)
        end

        # Making a book takes seconds, and every import waiting on the edition
        # may give up on it meanwhile (SetAside): the book would then belong to
        # a finished import, hidden for good and on nobody's list. CreateBook
        # ends by updating the edition, which waits for SetAside's lock on it,
        # so from there on the rows are as SetAside left them, and a later
        # SetAside sees the book and keeps its rows. If no row waits any more,
        # everything made is undone. With an import named, its own run is
        # making the book, and only a rejection takes its rows away meanwhile:
        # the recovery sweep deletes what a rejected import made.
        def create(import, page:, author_names:)
          result = nil
          ActiveRecord::Base.transaction(requires_new: true) do
            result = CreateBook.call(edition: @edition, import: import, match: @match || match_from_decision, importer: @importer,
              page: page, author_names: author_names)
            next if @import || awaited?

            result = nil
            raise ActiveRecord::Rollback
          end
          return result if result

          @edition.reload
          done(:released)
        end

        def awaited?
          waiting_imports.exists?
        end

        def waiting_imports
          ::Books::GoodreadsImport.member.where(id: @edition.import_rows.pending.select(:import_id)).where.not(review_status: :rejected)
        end

        # Under CreateBook's signature lock, so a racing settle or creation of
        # the same edition sees one or the other.
        def park(verification)
          ActiveRecord::Base.transaction(requires_new: true) do
            CreateBook.lock(@edition)
            @edition.reload
            next done(:cached) if settled?

            decision = @match&.decision || @edition.match_decision
            @edition.update!(book: nil, resolution: :parked, verification: verification, match_decision: decision,
              resolved_at: Time.current, pending_import: nil)
            # Nothing was created, so there is nothing to review.
            decision.update!(needs_review: false) if decision&.needs_review?
            @edition.import_rows.pending.update_all(outcome: ::Books::GoodreadsImportRow.outcomes[:parked],
              outcome_detail: PARKED_DETAIL.fetch(verification), updated_at: Time.current)
            done(:parked)
          end
        end

        # The finder's answer as the edition kept it: the books it considered
        # (so CreateBook still never adopts one it turned down) and the
        # decision. The external answer is not kept, so Open Library is asked
        # again; for a verified creation it would be anyway, because the
        # page's title replaces the edition's.
        def match_from_decision
          decision = @edition.match_decision
          considered = Array(decision&.candidates).filter_map do |snapshot|
            next unless snapshot["record_type"] == "Books::Book"

            book = ::Books::Book.find_by(id: snapshot["record_id"])
            ::DataImporters::Candidate.new(record: book) if book
          end
          ::DataImporters::Match.new(outcome: :unmatched, record: nil, confidence: decision&.confidence&.to_sym,
            decided_by: decision&.decided_by&.to_sym, reason: decision&.reason, candidates: considered, decision: decision)
        end

        # A rejected import owns nothing new: a book made for it would be
        # provisional with nobody left to review it. Nor does one that gave up
        # on the edition (no pending row on it left): its member would never
        # be shown the book and nobody would publish it. Nor does a legacy
        # replay import, which never waits for a page and has no reader to
        # show a book to.
        def owning_import
          pending = @edition.pending_import
          return pending if pending&.member? && !pending.review_rejected?

          waiting_imports.order(:id).last
        end

        # Nothing waits for the edition, so its decision has nothing left to
        # review; as when parking, it leaves the queue.
        def release
          @edition.update!(verification: :not_needed, pending_import: nil)
          @edition.match_decision.update!(needs_review: false) if @edition.match_decision&.needs_review?
          done(:released)
        end

        # Another path gave the edition its book (a re-import verdict can) and
        # left it marked as waiting for a page: no import may wait on that for
        # ever, and nothing will ask Goodreads for it.
        def settled_already
          if @edition.verification_pending?
            @edition.update!(verification: :not_needed, pending_import: nil, lookup_requested_at: nil, lookup_after: nil)
          end
          done(:cached)
        end

        def settled?
          @edition.resolved_at.present? && (@edition.book_id.present? || @edition.parked?)
        end

        def done(outcome)
          Result.new(success?: true, data: {edition: @edition, outcome: outcome}, errors: [])
        end
      end
    end
  end
end
