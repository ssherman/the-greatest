# frozen_string_literal: true

module Services
  module Books
    module AuthorDuplicates
      # Every book we hold by the given authors, as plain values the comparison can use without the
      # database: catalog books only, none being rebuilt, each once, ranked ones first by rank and then
      # the rest by title. Reads in three queries however many books there are.
      class BookList
        Entry = Data.define(:id, :title, :subtitle, :alternate_titles, :year, :collection, :ranked)

        def self.call(author_ids)
          ids = Array(author_ids).uniq
          return [] if ids.empty?

          books = ::Books::Book.catalog.where(id: ::Books::BookAuthor.where(author_id: ids).select(:book_id)).to_a
          rebuilding = ::Services::DuplicateCandidates::BeingRebuilt.book_ids(books.map(&:id))
          books.reject! { |book| rebuilding.include?(book.id) }
          ranks = ranks_for(books.map(&:id))

          books.sort_by { |book| [ranks[book.id] || Float::INFINITY, book.title.downcase, book.id] }.map do |book|
            Entry.new(id: book.id, title: book.title, subtitle: book.subtitle, alternate_titles: book.alternate_titles,
              year: book.first_published_year, collection: book.collection?, ranked: !ranks[book.id].nil?)
          end
        end

        # {book_id => rank} for the books with a rank in the default ranking.
        def self.ranks_for(book_ids)
          configuration = ::Books::RankingConfiguration.default_primary
          return {} if configuration.nil? || book_ids.empty?

          ::RankedItem.where(ranking_configuration_id: configuration.id, item_type: "Books::Book", item_id: book_ids)
            .pluck(:item_id, :rank).to_h.compact
        end
        private_class_method :ranks_for
      end
    end
  end
end
