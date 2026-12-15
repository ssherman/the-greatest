# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module Countries
      class DeleteTest < ActiveSupport::TestCase
        setup do
          @mixed = ::Books::Country.create!(name: "Korean American", slug: "korean-american")
          @korean = ::Books::Country.create!(name: "Korean", slug: "korean")
          @american = ::Books::Country.create!(name: "American", slug: "american")
          @book = ::Books::Book.create!(title: "Linked", first_published_year: 1900, original_language: languages(:english))
          @book.book_countries.create!(country: @mixed)
          @author = ::Books::Author.create!(name: "A Writer")
          @existing = ::Books::Author.create!(name: "B Writer")
          ::Books::AuthorCountry.create!(author: @author, country: @mixed)
          ::Books::AuthorCountry.create!(author: @existing, country: @mixed)
          ::Books::AuthorCountry.create!(author: @existing, country: @korean)
        end

        test "unlinks books, relinks authors without duplicates, removes the row" do
          result = Delete.call(country: @mixed, authors_to: [@korean, @american])

          assert result.success?
          assert_equal [@book.id], result.data[:book_ids]
          assert_equal 1, result.data[:books_unlinked]
          assert_equal 3, result.data[:authors_relinked]
          assert_equal [@american.id, @korean.id].sort, @author.author_countries.pluck(:country_id).sort
          assert_equal [@american.id, @korean.id].sort, @existing.author_countries.pluck(:country_id).sort
          assert_empty @book.reload.book_countries
          assert_not ::Books::Country.exists?(@mixed.id)
        end

        test "with no authors_to authors simply lose the link" do
          Delete.call(country: @mixed)

          assert_empty @author.author_countries.reload
        end

        test "queues a reindex for each unlinked book" do
          assert_difference -> { SearchIndexRequest.where(parent: @book, action: :index_item).count }, 1 do
            Delete.call(country: @mixed)
          end
        end
      end
    end
  end
end
