# frozen_string_literal: true

module Services
  module Books
    module Covers
      module Sweep
        # The sweep's whole attempt on one book, ending in exactly one sweep row
        # in the ledger: its own edition images first, then the cover on its
        # Goodreads page. Performs no Goodreads fetch. A book whose page is not
        # held yet comes back as :needs_fetch (no row written) for the caller to
        # fetch and run again with fetched: true.
        class RunBook
          Result = Struct.new(:success?, :data, :errors, keyword_init: true)

          def self.call(**)
            new(**).call
          end

          def initialize(book:, fetched: false)
            @book = book
            @fetched = fetched
            @attempts = []
          end

          def call
            edition = EditionCover.call(book: @book)
            @attempts = edition.data[:attempts].map { |attempt| JSON.parse(attempt.to_json) }
            return finish(:applied, "edition") if edition.data[:outcome] == :applied

            goodreads_id = goodreads_book_id
            return finish(:nothing_to_apply, "no_goodreads_id") unless goodreads_id

            page = held_page(goodreads_id)
            return needs_fetch(goodreads_id) if page == :needs_fetch
            return finish(:nothing_to_apply, "goodreads_no_cover", goodreads_book_id: goodreads_id) unless page

            from_page(page, goodreads_id)
          end

          private

          def from_page(page, goodreads_id)
            verdict = GoodreadsEnrichment::PageCheck.call(book: @book, page: page)
            unless verdict.ok
              return finish(:nothing_to_apply, "page_check_failed", goodreads_book_id: goodreads_id) unless verdict.reason == "title_mismatch"

              lead = {"goodreads_book_id" => goodreads_id, "page_title" => page.title, "cover_url" => page.cover_url}
              return finish(:nothing_to_apply, "title_lead", goodreads_book_id: goodreads_id, lead: lead)
            end

            result = Attach.call(target: @book, source: "goodreads", url: page.cover_url)
            outcome, reason = result.data.values_at(:outcome, :reason)
            @attempts << {"source" => "goodreads", "outcome" => outcome.to_s, "reason" => reason}
            case outcome
            when :applied then finish(:applied, "goodreads", goodreads_book_id: goodreads_id)
            when :refused then finish(:nothing_to_apply, "all_refused", goodreads_book_id: goodreads_id)
            when :failed then finish(:failed, "download_failed", goodreads_book_id: goodreads_id, error: reason)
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
              .filter_map { |value| Integer(value, exception: false) if value.match?(/\A\d{1,15}\z/) }.first
          end

          def needs_fetch(goodreads_id)
            Result.new(success?: true, errors: [], data: {status: :needs_fetch, goodreads_book_id: goodreads_id, enrichment: nil})
          end

          def finish(outcome, reason, goodreads_book_id: nil, lead: nil, error: nil)
            facts = {"attempts" => @attempts}
            facts["lead"] = lead if lead
            row = Ledger.record(book: @book, mode: :sourced, provider: "sweep", outcome: outcome, reason: reason, facts: facts, error: error)
            Result.new(success?: outcome != :failed, errors: Array(error), data: {status: :done, goodreads_book_id: goodreads_book_id, enrichment: row})
          end
        end
      end
    end
  end
end
