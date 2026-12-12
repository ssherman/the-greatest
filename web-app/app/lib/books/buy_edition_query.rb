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

    # The English rule shared with the Bookshop.org fallback order. Matches on
    # the name as well as the ISO codes: production's languages rows carry no
    # ISO codes (English is just name "English"), so an ISO-only check treated
    # every English edition as a translation.
    def self.english_or_unknown?(edition)
      return true if edition.language_id.nil?

      language = edition.language
      return false if language.nil?

      language.iso_639_1 == "en" || language.iso_639_3 == "eng" || language.name.to_s.strip.casecmp?("English")
    end

    def self.new_listing?(edition)
      listings = edition.metadata.dig("amazon", "offersV2", "listings")
      Array(listings).any? { |listing| listing.dig("condition", "value") == "New" }
    end

    # An edition can hold several ASINs (an Amazon reissue adds one). Prefer the
    # ASIN of the product last written to metadata["amazon"], else the lowest id,
    # so the answer is deterministic. Uses the loaded association: no query.
    def self.asin_for(edition)
      asins = edition.identifiers.select { |identifier| identifier.identifier_type == ASIN_TYPE }
      current = edition.metadata.dig("amazon", "asin")
      match = asins.find { |identifier| identifier.value == current } if current.present?
      (match || asins.min_by(&:id))&.value
    end

    private

    def english_or_unknown?(edition) = self.class.english_or_unknown?(edition)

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
