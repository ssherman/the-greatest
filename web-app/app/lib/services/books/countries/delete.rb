# frozen_string_literal: true

module Services
  module Books
    module Countries
      # Removes a country that is not a nationality. Its book links are destroyed (the books
      # are re-judged elsewhere; their ids come back), its authors are re-linked to
      # `authors_to` (skipping any they already have), then the row is removed. One transaction.
      class Delete
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        def self.call(country:, authors_to: [])
          new(country: country, authors_to: authors_to).call
        end

        def initialize(country:, authors_to: [])
          @country = country
          @authors_to = authors_to
        end

        def call
          data = ActiveRecord::Base.transaction do
            book_ids = []
            ::Books::BookCountry.where(country_id: @country.id).order(:id).to_a.each do |link|
              book_ids << link.book_id
              link.destroy!
            end

            relinked = 0
            ::Books::AuthorCountry.where(country_id: @country.id).order(:id).to_a.each do |link|
              @authors_to.each do |target|
                next if ::Books::AuthorCountry.exists?(author_id: link.author_id, country_id: target.id)
                ::Books::AuthorCountry.create!(author_id: link.author_id, country_id: target.id)
                relinked += 1
              end
              link.destroy!
            end

            searches = SavedSearchIds.rewrite(@country.id)
            ::Books::Country.find(@country.id).destroy!
            book_ids.uniq.each do |id|
              SearchIndexRequest.create!(parent_type: "Books::Book", parent_id: id, action: :index_item)
            end

            {books_unlinked: book_ids.size, authors_relinked: relinked, book_ids: book_ids.uniq, saved_searches: searches}
          end
          Result.new(success?: true, data: data, errors: [])
        end
      end
    end
  end
end
