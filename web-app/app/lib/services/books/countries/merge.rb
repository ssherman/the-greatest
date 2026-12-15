# frozen_string_literal: true

module Services
  module Books
    module Countries
      # Folds one country into another: its book and author links move to `into` (a link the
      # target already has is dropped instead), then the country row is removed. One
      # transaction. Links go through update!/destroy! and the counts are recounted after.
      class Merge
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        def self.call(from:, into:)
          new(from: from, into: into).call
        end

        def initialize(from:, into:)
          @from = from
          @into = into
        end

        def call
          return Result.new(success?: false, data: nil, errors: ["cannot merge a country into itself"]) if @from.id == @into.id

          data = ActiveRecord::Base.transaction do
            moved = deduped = authors_moved = 0
            book_ids = []

            ::Books::BookCountry.where(country_id: @from.id).order(:id).to_a.each do |link|
              if ::Books::BookCountry.exists?(book_id: link.book_id, country_id: @into.id)
                link.destroy!
                deduped += 1
              else
                link.update!(country_id: @into.id)
                moved += 1
              end
              book_ids << link.book_id
            end

            ::Books::AuthorCountry.where(country_id: @from.id).order(:id).to_a.each do |link|
              if ::Books::AuthorCountry.exists?(author_id: link.author_id, country_id: @into.id)
                link.destroy!
              else
                link.update!(country_id: @into.id)
                authors_moved += 1
              end
            end

            searches = SavedSearchIds.rewrite(@from.id, @into.id)
            ::Books::Country.reset_counters(@into.id, :book_countries)
            ::Books::Country.find(@from.id).destroy!
            book_ids.uniq.each do |id|
              SearchIndexRequest.create!(parent_type: "Books::Book", parent_id: id, action: :index_item)
            end

            {books_moved: moved, books_deduped: deduped, authors_moved: authors_moved, saved_searches: searches}
          end
          Result.new(success?: true, data: data, errors: [])
        end
      end
    end
  end
end
