# frozen_string_literal: true

module Services
  module Books
    module AuthorDuplicates
      # The author records that may be the same person as `author`: those sharing one of its name
      # keys, or a Latin spelling of it (the stored latin_key of either side; store it on the
      # author's check row first). Snapshot decides who shares a name and which pairs were dismissed;
      # this drops provisional authors (a revert may delete one), placeholders and places and keeps at most MAX, those with the most books.
      # Changes nothing.
      class Group
        MAX = 30

        def self.call(author:)
          new(author).call
        end

        def initialize(author)
          @author = author
        end

        def call
          ids = Snapshot.call([@author.id])[@author.id].author_ids - [@author.id]
          return [preloaded(@author)] if ids.empty?

          others = ::Books::Author.catalog.where(id: ids).includes(:identifiers).to_a
            .select { |other| Services::Books::Authors::AuthorKind.kind(other) == :person }
          [preloaded(@author), *busiest(others)]
        end

        private

        def preloaded(author)
          ActiveRecord::Associations::Preloader.new(records: [author], associations: :identifiers).call
          author
        end

        def busiest(others)
          books = ::Books::BookAuthor.where(author_id: others.map(&:id)).group(:author_id).count
          others.sort_by { |other| [-books.fetch(other.id, 0), other.id] }.first(MAX - 1)
        end
      end
    end
  end
end
