# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module Countries
      class CleanupTest < ActiveSupport::TestCase
        setup do
          @english = ::Books::Country.create!(name: "English", slug: "english")
          @british = ::Books::Country.create!(name: "British", slug: "british")
          @korean = ::Books::Country.create!(name: "Korean", slug: "korean")
          @american = ::Books::Country.create!(name: "American", slug: "american")
          @mixed = ::Books::Country.create!(name: "Korean American", slug: "korean-american")
          @word = ::Books::Country.create!(name: "Krakatoa", slug: "krakatoa")
          lang = languages(:english)
          @english_book = ::Books::Book.create!(title: "English Book", first_published_year: 1900, original_language: lang)
          @orphan = ::Books::Book.create!(title: "Orphan", first_published_year: 1900, original_language: lang)
          @kept = ::Books::Book.create!(title: "Kept", first_published_year: 1900, original_language: lang)
          @english_book.book_countries.create!(country: @english)
          @orphan.book_countries.create!(country: @word)
          @kept.book_countries.create!(country: @word)
          @kept.book_countries.create!(country: @british)
          @author = ::Books::Author.create!(name: "A Writer")
          ::Books::AuthorCountry.create!(author: @author, country: @mixed)
          @map = CleanupMap.new(
            merges: {"english" => "british", "absent" => "british"},
            deletions: {"korean-american" => %w[korean american], "krakatoa" => [], "gone" => []}
          )
        end

        test "dry run writes nothing and reports counts" do
          search = ::Books::SavedSearch.new(user: users(:regular_user), name: "s", criteria: {"included_country_ids" => [@english.id]})
          search.save!(validate: false)
          assert_no_difference ["::Books::Country.count", "::Books::BookCountry.count", "::Books::AuthorCountry.count", "SearchIndexRequest.count"] do
            result = Cleanup.call(map: @map)
            assert_equal [1, 0, 0], result.data[:actions].map { it[:saved_searches] }
            assert_equal [@english.id], search.reload.criteria["included_country_ids"]

            assert result.success?
            assert_equal [
              {slug: "english", action: :merge, into: "british", books: 1, authors: 0, saved_searches: 1},
              {slug: "korean-american", action: :delete, into: %w[korean american], books: 0, authors: 1, saved_searches: 0},
              {slug: "krakatoa", action: :delete, into: [], books: 2, authors: 0, saved_searches: 0}
            ], result.data[:actions]
            assert_equal %w[absent gone], result.data[:skipped]
            assert_equal [@orphan.id], result.data[:book_ids_left_without_origin]
          end
        end

        test "apply performs the actions and a second run does nothing" do
          result = Cleanup.call(map: @map, apply: true)

          assert_equal 3, result.data[:actions].size
          assert_equal [@orphan.id], result.data[:book_ids_left_without_origin]
          assert_equal %w[british], ::Books::Country.where(slug: %w[english british krakatoa korean-american]).pluck(:slug)
          assert_equal [@british.id], @english_book.reload.book_countries.pluck(:country_id)
          assert_equal [@american.id, @korean.id].sort, @author.author_countries.pluck(:country_id).sort

          again = Cleanup.call(map: @map, apply: true)
          assert_empty again.data[:actions]
          assert_equal %w[absent english gone korean-american krakatoa], again.data[:skipped].sort
          assert_empty again.data[:book_ids_left_without_origin]
        end

        test "a deletion's authors_to that is merged resolves to the survivor" do
          map = CleanupMap.new(merges: {"english" => "british"}, deletions: {"korean-american" => %w[english]})
          Cleanup.call(map: map, apply: true)

          assert_equal [@british.id], @author.author_countries.pluck(:country_id)
        end

        test "refuses and writes nothing when a deletion's authors_to country is missing" do
          @american.destroy!
          assert_no_difference ["::Books::Country.count", "::Books::BookCountry.count", "::Books::AuthorCountry.count"] do
            result = Cleanup.call(map: @map, apply: true)

            assert_not result.success?
            assert_match(/american/, result.errors.first)
          end
        end

        test "stops with a failure when a step fails" do
          Merge.stubs(:call).returns(Merge::Result.new(success?: false, data: nil, errors: ["boom"]))
          result = Cleanup.call(map: @map, apply: true)

          assert_not result.success?
          assert_match(/boom/, result.errors.first)
        end

        test "a failed deletion keeps the orphan ids already collected" do
          ok = Delete::Result.new(success?: true, data: {book_ids: [@orphan.id]}, errors: [])
          bad = Delete::Result.new(success?: false, data: nil, errors: ["boom"])
          Delete.stubs(:call).returns(ok, bad)

          result = Cleanup.call(map: @map, apply: true)

          assert_not result.success?
          assert_equal [@orphan.id], result.data[:book_ids_touched]
          assert_match(/book ids already touched: #{@orphan.id}/, result.errors.first)
        end

        test "a deletion that raises still reports the orphan ids already collected" do
          ok = Delete::Result.new(success?: true, data: {book_ids: [@orphan.id]}, errors: [])
          Delete.stubs(:call).returns(ok).then.raises(ActiveRecord::Deadlocked, "deadlock detected")

          result = Cleanup.call(map: @map, apply: true)

          assert_not result.success?
          assert_equal [@orphan.id], result.data[:book_ids_touched]
          assert_match(/korean-american|krakatoa/, result.errors.first)
          assert_match(/deadlock detected/, result.errors.first)
          assert_match(/book ids already touched: #{@orphan.id}/, result.errors.first)
        end

        test "a merge that raises fails the run without raising" do
          Merge.stubs(:call).raises(ActiveRecord::Deadlocked, "deadlock detected")

          result = Cleanup.call(map: @map, apply: true)

          assert_not result.success?
          assert_match(/english: .*deadlock detected/, result.errors.first)
        end

        test "refuses and writes nothing when a survivor is missing" do
          @british.destroy!
          assert_no_difference ["::Books::Country.count", "::Books::BookCountry.count"] do
            result = Cleanup.call(map: @map, apply: true)

            assert_not result.success?
            assert_match(/british/, result.errors.first)
          end
        end
      end
    end
  end
end
