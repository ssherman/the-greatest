# frozen_string_literal: true

module Services
  module Books
    module Covers
      module Sweep
        # The sweep's whole attempt on one book, ending in exactly one sweep row
        # in the ledger: its own edition images first, then the cover on its
        # Goodreads page. Performs no Goodreads fetch. A book whose page is not
        # held yet comes back as :needs_fetch (no row written) for the caller to
        # fetch and run again with fetched: true. The :needs_fetch answer carries
        # prior (what the edition walk did, as plain JSON); the second run takes it
        # back as prior: and skips the walk, so the row still records an edition
        # cover applied before the fetch.
        class RunBook
          Result = Struct.new(:success?, :data, :errors, keyword_init: true)

          def self.call(**)
            new(**).call
          end

          def initialize(book:, fetched: false, prior: nil)
            @book = book
            @fetched = fetched
            @prior = prior
            @attempts = []
          end

          def call
            @prior ? seed_from_prior : walk_editions
            # Done once the cover is one nobody should replace; a small one (a
            # 120px edition image) sends the book on to Goodreads.
            cover = @book.images.primary.order(:id).last
            return finish(:nothing_to_apply, "existing_cover_kept") if cover && !Rules.upgradeable?(cover)

            goodreads_id = goodreads_book_id
            return finish(:nothing_to_apply, "no_goodreads_id") unless goodreads_id

            page = held_page(goodreads_id)
            return needs_fetch(goodreads_id) if page == :needs_fetch
            return finish(:nothing_to_apply, "goodreads_no_cover", goodreads_book_id: goodreads_id) unless page

            from_page(page, goodreads_id)
          end

          private

          def walk_editions
            edition = EditionCover.call(book: @book)
            @attempts = edition.data[:attempts].map { |attempt| JSON.parse(attempt.to_json) }
            @applied = "edition" if edition.data[:outcome] == :applied
          end

          def seed_from_prior
            @attempts = Array(@prior["attempts"])
            @applied = @prior["applied_reason"] if @prior["applied"]
          end

          def from_page(page, goodreads_id)
            verdict = GoodreadsEnrichment::PageCheck.call(book: @book, page: page)
            unless verdict.ok
              # A lead is a page that fails on its title and on nothing else.
              others = (verdict.reason == "title_mismatch") ? GoodreadsEnrichment::PageCheck.call(book: @book, page: page, skip_title: true) : verdict
              return finish(:nothing_to_apply, "page_check_failed", goodreads_book_id: goodreads_id, check: others.reason || verdict.reason) unless others.ok

              lead = {"goodreads_book_id" => goodreads_id, "page_title" => page.title, "cover_url" => page.cover_url}
              return finish(:nothing_to_apply, "title_lead", goodreads_book_id: goodreads_id, lead: lead)
            end

            result = Attach.call(target: @book, source: "goodreads", url: page.cover_url)
            outcome, reason = result.data.values_at(:outcome, :reason)
            @attempts << {"source" => "goodreads", "url" => page.cover_url, "outcome" => outcome.to_s, "reason" => reason}
            case outcome
            when :applied
              @applied = "goodreads"
              finish(:applied, "goodreads", goodreads_book_id: goodreads_id)
            when :refused then finish(:nothing_to_apply, "all_refused", goodreads_book_id: goodreads_id)
            # A failed download is a retry later, not a failure of the book.
            when :failed then finish(:nothing_to_apply, "download_failed", goodreads_book_id: goodreads_id, error: reason)
            else finish(:nothing_to_apply, reason || "existing_cover_kept", goodreads_book_id: goodreads_id)
            end
          end

          # The page to take a cover from; nil when Goodreads has none for this
          # book; :needs_fetch when a fetch could still turn one up.
          def held_page(goodreads_id)
            page = ::Books::GoodreadsPage.find_by(goodreads_book_id: goodreads_id)
            return unfetched if page.nil?
            return nil if page.outcome_not_found?

            page = reparsed(page)
            return page if page.outcome_found? && page.cover_url.present?
            return nil if page.outcome_found? && current_version?(page) && page.html.attached?

            unfetched
          end

          # A stored page read by an older parser is re-read before its cover_url
          # is looked at, as the Goodreads step does.
          def reparsed(page)
            return page unless page.outcome_found? && page.html.attached? && !current_version?(page)

            GoodreadsPages::Reparse.call(page: page)
          end

          def current_version?(page) = page.parser_version.to_i >= ::Books::Goodreads::BookPage::VERSION

          # No usable row: a fetch is wanted, unless one just happened.
          def unfetched = @fetched ? nil : :needs_fetch

          # The first Goodreads id identifier that is a plain number; production
          # holds slugs and junk in that field, which are not ids.
          def goodreads_book_id
            @book.identifiers.where(identifier_type: Candidates::GOODREADS_ID).order(:id).pluck(:value)
              .filter_map { |value| Integer(value, 10, exception: false) if value.match?(/\A\d{1,15}\z/) }.first
          end

          def needs_fetch(goodreads_id)
            Result.new(success?: true, errors: [], data: {status: :needs_fetch, goodreads_book_id: goodreads_id, enrichment: nil,
                                                          prior: {"attempts" => @attempts, "applied" => !@applied.nil?, "applied_reason" => @applied}})
          end

          # One row per finished book. A cover applied by an earlier step stays the
          # book's result when a later step finds nothing better.
          def finish(outcome, reason, goodreads_book_id: nil, lead: nil, error: nil, check: nil)
            # A failed download keeps its reason, so Candidates' retry still reopens the book.
            outcome, reason = :applied, (reason == "download_failed") ? reason : @applied if @applied && outcome != :applied
            facts = {"attempts" => @attempts}
            facts["lead"] = lead if lead
            facts["page_check"] = check if check
            row = Ledger.record(book: @book, mode: :sourced, provider: "sweep", outcome: outcome, reason: reason, facts: facts, error: error)
            Result.new(success?: true, errors: [], data: {status: :done, goodreads_book_id: goodreads_book_id, enrichment: row})
          end
        end
      end
    end
  end
end
