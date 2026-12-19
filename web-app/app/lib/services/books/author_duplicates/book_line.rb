# frozen_string_literal: true

module Services
  module Books
    module AuthorDuplicates
      # One book as a line of text for the AI: title, alternate titles, year, and whether it is a
      # collection or ranked. Shared by the whole-list comparison and the check before an import.
      class BookLine
        MAX_ALTERNATES = 10

        def self.call(entry)
          title = ::DataImporters::Books::Book::TitleForms.full(entry.title, entry.subtitle)
          [
            title,
            (entry.alternate_titles.any? ? "also: #{entry.alternate_titles.first(MAX_ALTERNATES).join("; ")}" : nil),
            entry.year,
            (entry.collection ? "collection" : nil),
            (entry.ranked ? "ranked" : nil)
          ].compact.join(" | ")
        end
      end
    end
  end
end
