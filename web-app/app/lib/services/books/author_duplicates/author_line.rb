# frozen_string_literal: true

module Services
  module Books
    module AuthorDuplicates
      # One author as a line of text for an AI comparing records: the profile line (names, life dates,
      # titles, countries), then a non-person kind and the external identifiers it holds.
      module AuthorLine
        IDENTIFIER_TYPES = %w[books_author_openlibrary_id books_author_wikidata_qid books_author_viaf].freeze

        module_function

        def call(author)
          parts = [::Services::Books::Authors::AuthorProfile.new(author).line]
          parts << "kind: #{author.kind}" if author.kind.present? && author.kind != "person"
          ids = author.identifiers.select { |i| IDENTIFIER_TYPES.include?(i.identifier_type) }
            .map { |i| "#{i.identifier_type.delete_prefix("books_author_")} #{i.value}" }
          parts << "ids: #{ids.join(", ")}" if ids.any?
          parts.join(" | ")
        end
      end
    end
  end
end
