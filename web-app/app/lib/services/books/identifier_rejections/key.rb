# frozen_string_literal: true

module Services
  module Books
    module IdentifierRejections
      # Turns a raw book or edition identifier into the key a rejection is
      # stored under, so one rejection covers every spelling of the same thing:
      # an ISBN-13, its ISBN-10, its EAN-13 and its ASIN are one publication.
      module Key
        FAMILY_TYPES = {
          "goodreads" => %w[books_work_goodreads_id books_edition_goodreads_id],
          "openlibrary_work" => %w[books_work_openlibrary_id books_work_openlibrary_duplicate_id],
          "openlibrary_edition" => %w[books_edition_openlibrary_id],
          "oclc" => %w[books_work_oclc_id books_edition_oclc_number],
          "wikidata" => %w[books_work_wikidata_qid],
          "librarything" => %w[books_work_librarything_id],
          "google" => %w[books_edition_google_id],
          "bookshop" => %w[books_edition_bookshop_org_id]
        }.freeze

        TYPE_FAMILY = FAMILY_TYPES.flat_map { |family, types| types.map { |type| [type, family] } }.to_h.freeze

        ISBN_TYPES = %w[books_work_isbn13 books_work_isbn10 books_edition_isbn13 books_edition_isbn10].freeze
        EAN_TYPES = %w[books_work_ean13 books_edition_ean13].freeze
        ASIN_TYPES = %w[books_work_asin books_edition_asin].freeze

        # [family, normalised value], or nil for a type a book never carries.
        def self.call(identifier_type, value)
          type = identifier_type.to_s
          raw = value.to_s

          if ISBN_TYPES.include?(type) || EAN_TYPES.include?(type)
            isbn_or_ean_key(raw)
          elsif ASIN_TYPES.include?(type)
            isbn = book_isbn(raw)
            isbn&.isbn10 ? ["isbn", isbn.isbn13] : ["asin", raw.strip.upcase]
          elsif (family = TYPE_FAMILY[type])
            [family, (family == "wikidata") ? raw.strip.upcase : raw.strip]
          end
        end

        # Every identifier_type whose stored values can key into this family.
        # Stored values are not normalised, so callers select rows of these
        # types and keep those whose Key.call equals the rejection key.
        def self.types_for(family)
          case family.to_s
          when "isbn" then ISBN_TYPES + EAN_TYPES + ASIN_TYPES
          when "ean13" then EAN_TYPES + ISBN_TYPES
          when "asin" then ASIN_TYPES
          else FAMILY_TYPES.fetch(family.to_s, [])
          end
        end

        # Every book- and edition-level [type, value] a rejection of this key covers.
        def self.equivalent_pairs(identifier_type, value)
          key = call(identifier_type, value)
          return [] unless key

          family, normalised = key
          return FAMILY_TYPES.fetch(family).map { |type| [type, normalised] } if FAMILY_TYPES.key?(family)

          isbn = (family == "isbn") ? ::Books::Isbn.normalize(normalised) : nil
          return pairs_for_text_key(family, normalised) unless isbn

          pairs = %w[books_work_isbn13 books_edition_isbn13 books_work_ean13 books_edition_ean13].map { |type| [type, isbn.isbn13] }
          if isbn.isbn10
            pairs += %w[books_work_isbn10 books_edition_isbn10 books_work_asin books_edition_asin].map { |type| [type, isbn.isbn10] }
          end
          pairs
        end

        # An EAN-13 or ASIN is an ISBN only when it is a valid one in the book
        # number ranges (978/979); any other checksum-valid EAN is a product code.
        def self.book_isbn(raw)
          isbn = ::Books::Isbn.normalize(raw)
          isbn if isbn&.isbn13&.start_with?("978", "979")
        end

        # Same value, same key, whichever of the ISBN or EAN types holds it. A
        # value that is not a valid ISBN keys on its cleaned text: isbn when it
        # has the shape of a 978/979 ISBN-13 or an ISBN-10, ean13 otherwise.
        def self.isbn_or_ean_key(raw)
          isbn = book_isbn(raw)
          return ["isbn", isbn.isbn13] if isbn

          cleaned = raw.gsub(/[^0-9A-Za-z]/, "").upcase
          isbn_shaped = cleaned.match?(/\A97[89]\d{10}\z/) || cleaned.match?(/\A\d{9}[\dX]\z/)
          [isbn_shaped ? "isbn" : "ean13", cleaned]
        end

        # A key that fell back to cleaned text (bad-checksum ISBN, plain EAN or ASIN).
        def self.pairs_for_text_key(family, normalised)
          types = case family
          when "isbn" then ISBN_TYPES
          when "ean13" then EAN_TYPES
          when "asin" then ASIN_TYPES
          else []
          end
          types.map { |type| [type, normalised] }
        end

        private_class_method :isbn_or_ean_key, :book_isbn, :pairs_for_text_key
      end
    end
  end
end
