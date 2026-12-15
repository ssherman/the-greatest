# frozen_string_literal: true

module Services
  module Books
    module Origin
      # Gives a book exactly one origin: destroys every country row it has and creates one
      # for `country`. Rows go through destroy! so the book_count counter cache stays right.
      # The book is locked for the swap, so two callers cannot interleave. The same country
      # already being the only one is a no-op (changed: false, no writes, no reindex).
      class Replace
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        def self.call(book:, country:)
          new(book: book, country: country).call
        end

        def initialize(book:, country:)
          @book = book
          @country = country
        end

        def call
          data = ActiveRecord::Base.transaction do
            book = ::Books::Book.lock.find(@book.id)
            rows = book.book_countries.includes(:country).to_a
            previous = rows.map { it.country.name }.sort

            if rows.size == 1 && rows.first.country_id == @country.id
              {previous: previous, current: @country.name, changed: false}
            else
              rows.each(&:destroy!)
              book.book_countries.create!(country: @country)
              SearchIndexRequest.create!(parent: book, action: :index_item)
              {previous: previous, current: @country.name, changed: true}
            end
          end
          @book.countries.reset
          @book.book_countries.reset
          Result.new(success?: true, data: data, errors: [])
        end
      end
    end
  end
end
