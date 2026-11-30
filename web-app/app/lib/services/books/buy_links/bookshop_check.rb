# frozen_string_literal: true

module Services
  module Books
    module BuyLinks
      # Finds which ISBN-13 of a book Bookshop.org stocks and records it on the
      # book's Bookshop.org BuyLink row (design spec 5.3).
      #
      # Each candidate is requested through the page fetcher at its affiliate URL.
      # A 200 that ends on a /p/ product page means stocked; a 404 means not
      # stocked, so the next candidate is tried. Any other answer (a 403, a 5xx, a
      # redirect to the home page) says nothing about stock, so it raises
      # Inconclusive and writes nothing. Fetcher errors propagate for the job's
      # retry.
      #
      # Candidates, ISBN-13 only and de-duplicated: the buy edition's ISBN-13, the
      # row's legacy_code, then the other physical editions, English or unknown
      # language first, then by popularity. A candidate the book has rejected (an
      # admin removed that ISBN from it) is dropped.
      class BookshopCheck
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        class Inconclusive < StandardError; end

        Candidate = Struct.new(:isbn13, :edition)

        def self.call(book:, client: ::PageFetcher::Client.new)
          new(book: book, client: client).call
        end

        def initialize(book:, client: ::PageFetcher::Client.new)
          @book = book
          @client = client
        end

        def call
          row = @book.buy_links.find_or_initialize_by(store: :bookshop_org)
          if row.persisted? && (row.pinned_code.present? || row.hidden?)
            return Result.new(success?: true, data: {link: row, outcome: :skipped}, errors: [])
          end

          found = candidates(row).find { |candidate| stocked?(candidate.isbn13) }

          if found
            row.assign_attributes(code: found.isbn13, variantable: found.edition, status: :available)
          else
            row.assign_attributes(code: nil, variantable: nil, status: :unavailable)
          end
          row.checked_at = Time.current
          row.save!

          Result.new(success?: true, data: {link: row, outcome: found ? :available : :unavailable}, errors: [])
        end

        private

        def stocked?(isbn13)
          page = @client.fetch(url_for(isbn13), wait_until: "load")
          if page.status == 200 && URI(page.final_url.to_s).path.start_with?("/p/")
            true
          elsif page.status == 404
            false
          else
            raise Inconclusive, "Bookshop.org answered #{page.status} (#{page.final_url}) for #{isbn13}"
          end
        end

        def url_for(isbn13)
          "https://bookshop.org/a/#{Rails.application.config.x.buy_links.bookshop_affiliate_id}/#{isbn13}"
        end

        def candidates(row)
          list = []
          buy_edition = @book.buy_links.find_by(store: :amazon)&.variantable
          list << Candidate.new(edition_isbn13(buy_edition), buy_edition) if buy_edition
          list << Candidate.new(row.legacy_code, nil) if row.legacy_code.present?
          physical_editions.each { |edition| list << Candidate.new(edition_isbn13(edition), edition) }

          rejections = ::Services::Books::IdentifierRejections::Check.new(@book)
          list.select(&:isbn13).uniq(&:isbn13).reject { |candidate| rejections.rejected?("books_edition_isbn13", candidate.isbn13) }
        end

        def physical_editions
          @book.editions
            .where(book_binding: ::Services::Books::AmazonProductService::PHYSICAL_BINDINGS)
            .preload(:identifiers, :language)
            .sort_by { |edition| [::Books::BuyEditionQuery.english_or_unknown?(edition) ? 0 : 1, edition.popularity || Float::INFINITY, edition.id] }
        end

        def edition_isbn13(edition)
          raw = edition.identifiers.find { |i| i.identifier_type == "books_edition_isbn13" }&.value
          raw ||= ::Books::BuyEditionQuery.asin_for(edition)
          ::Books::Isbn.normalize(raw)&.isbn13
        end
      end
    end
  end
end
