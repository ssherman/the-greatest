module Books
  # Picks the one edition both the Amazon and Bookshop.org buy links point at
  # (design spec 5.2). Candidates are physical editions that have an ASIN. English
  # or unknown-language editions win over translations, but a book that only has
  # translations still gets one. Among those: fresh first, then a New listing,
  # then the best (lowest) Amazon sales rank, then id for a stable tie-break.
  class BuyEditionQuery
    ASIN_TYPE = "books_edition_asin"

    # fresh_edition_ids: editions whose Amazon data was just refreshed. Empty
    # means "no freshness information", so every edition counts as fresh.
    def initialize(book:, fresh_edition_ids: [])
      @book = book
      @fresh_edition_ids = Array(fresh_edition_ids)
    end

    def call
      candidates = @book.editions
        .where(book_binding: ::Services::Books::AmazonProductService::PHYSICAL_BINDINGS)
        .preload(:identifiers, :language)
        .select { |edition| self.class.asin_for(edition) }

      preferred = candidates.select { |edition| english_or_unknown?(edition) }
      candidates = preferred if preferred.any?

      candidates.min_by { |edition| sort_key(edition) }
    end

    def self.new_listing?(edition)
      listings = edition.metadata.dig("amazon", "offersV2", "listings")
      Array(listings).any? { |listing| listing.dig("condition", "value") == "New" }
    end

    # Uses the loaded association so a preloaded edition costs no query.
    def self.asin_for(edition)
      edition.identifiers.find { |identifier| identifier.identifier_type == ASIN_TYPE }&.value
    end

    private

    def english_or_unknown?(edition)
      edition.language_id.nil? || edition.language&.iso_639_1 == "en"
    end

    def fresh?(edition)
      @fresh_edition_ids.empty? || @fresh_edition_ids.include?(edition.id)
    end

    def sort_key(edition)
      [
        fresh?(edition) ? 0 : 1,
        self.class.new_listing?(edition) ? 0 : 1,
        edition.popularity || Float::INFINITY,
        edition.id
      ]
    end
  end
end
