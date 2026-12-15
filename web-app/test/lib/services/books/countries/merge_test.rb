# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module Countries
      class MergeTest < ActiveSupport::TestCase
        setup do
          @english = ::Books::Country.create!(name: "English", slug: "english")
          @british = ::Books::Country.create!(name: "British", slug: "british")
          lang = languages(:english)
          @both = ::Books::Book.create!(title: "Both", first_published_year: 1900, original_language: lang)
          @only = ::Books::Book.create!(title: "Only English", first_published_year: 1900, original_language: lang)
          @both.book_countries.create!(country: @english)
          @both.book_countries.create!(country: @british)
          @only.book_countries.create!(country: @english)
          @author = ::Books::Author.create!(name: "A Writer")
          @both_author = ::Books::Author.create!(name: "B Writer")
          ::Books::AuthorCountry.create!(author: @author, country: @english)
          ::Books::AuthorCountry.create!(author: @both_author, country: @english)
          ::Books::AuthorCountry.create!(author: @both_author, country: @british)
          ::Books::Country.reset_counters(@english.id, :book_countries)
          ::Books::Country.reset_counters(@british.id, :book_countries)
        end

        test "moves, dedupes, recounts and removes the source" do
          result = Merge.call(from: @english, into: @british)

          assert result.success?
          assert_equal({books_moved: 1, books_deduped: 1, authors_moved: 1}, result.data)
          assert_equal [@british.id], @both.reload.book_countries.pluck(:country_id)
          assert_equal [@british.id], @only.reload.book_countries.pluck(:country_id)
          assert_equal [@british.id], @author.author_countries.pluck(:country_id)
          assert_equal [@british.id], @both_author.author_countries.pluck(:country_id)
          assert_equal 2, @british.reload.book_count
          assert_not ::Books::Country.exists?(@english.id)
        end

        test "queues one reindex per touched book" do
          assert_difference -> { SearchIndexRequest.where(parent_type: "Books::Book", action: :index_item).count }, 2 do
            Merge.call(from: @english, into: @british)
          end
        end

        test "refuses to merge a country into itself" do
          result = Merge.call(from: @english, into: @english)

          assert_not result.success?
          assert ::Books::Country.exists?(@english.id)
        end
      end
    end
  end
end
