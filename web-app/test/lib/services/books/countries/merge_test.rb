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
          assert_equal({books_moved: 1, books_deduped: 1, authors_moved: 1, saved_searches: 0}, result.data)
          assert_equal [@british.id], @both.reload.book_countries.pluck(:country_id)
          assert_equal [@british.id], @only.reload.book_countries.pluck(:country_id)
          assert_equal [@british.id], @author.author_countries.pluck(:country_id)
          assert_equal [@british.id], @both_author.author_countries.pluck(:country_id)
          assert_equal 2, @british.reload.book_count
          assert_not ::Books::Country.exists?(@english.id)
        end

        test "rewrites saved search ids, keeping their type and deduping" do
          s1 = ::Books::SavedSearch.new(user: users(:regular_user), name: "s1", criteria: {"included_country_ids" => [@english.id, 99_999_001], "excluded_country_ids" => [@english.id.to_s]})
          s2 = ::Books::SavedSearch.new(user: users(:regular_user), name: "s2", criteria: {"included_country_ids" => [@english.id, @british.id]})
          s3 = ::Books::SavedSearch.new(user: users(:regular_user), name: "s3", criteria: {"included_country_ids" => [99_999_001]})
          [s1, s2, s3].each { it.save!(validate: false) }

          result = Merge.call(from: @english, into: @british)

          assert_equal 2, result.data[:saved_searches]
          assert_equal [@british.id, 99_999_001], s1.reload.criteria["included_country_ids"]
          assert_equal [@british.id.to_s], s1.criteria["excluded_country_ids"]
          assert_equal [@british.id], s2.reload.criteria["included_country_ids"]
          assert_equal [99_999_001], s3.reload.criteria["included_country_ids"]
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
