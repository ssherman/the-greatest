# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module Origin
      class DropPlaceholdersTest < ActiveSupport::TestCase
        setup do
          @unknown = books_countries(:unknown)
          @multiple = ::Books::Country.find_or_create_by!(name: "Multiple", slug: "multiple")
          @french = books_countries(:french)
          @japanese = books_countries(:japanese)

          @mixed = new_book("Real plus placeholders", @french, @unknown, @multiple)
          @placeholders_only = new_book("Only placeholders", @unknown, @multiple)
          @two_real = new_book("Two real", @french, @japanese, @unknown)
          @single = new_book("Single real", @japanese)
        end

        def new_book(title, *countries)
          book = ::Books::Book.create!(title: title, first_published_year: 1900)
          countries.each { |country| ::Books::BookCountry.create!(book: book, country: country) }
          book
        end

        def names(book) = book.reload.countries.map(&:name).sort

        test "the dry run reports the books it would change and writes nothing" do
          result = nil
          assert_no_difference -> { ::Books::BookCountry.count } do
            assert_no_difference -> { SearchIndexRequest.count } do
              result = DropPlaceholders.call
            end
          end

          assert result.success?
          assert_equal [@mixed.id, @two_real.id].sort, result.data[:book_ids]
          assert_equal 3, result.data[:links_removed]
        end

        test "apply drops placeholders only where the book also has a real origin" do
          result = DropPlaceholders.call(apply: true)

          assert_equal 3, result.data[:links_removed]
          assert_equal ["French"], names(@mixed)
          assert_equal %w[French Japanese], names(@two_real)
          assert_equal %w[Multiple Unknown], names(@placeholders_only)
          assert_equal ["Japanese"], names(@single)
        end

        test "apply keeps the counter cache right and reindexes each changed book once" do
          assert_difference -> { SearchIndexRequest.count }, 2 do
            assert_difference -> { @unknown.reload.book_count }, -2 do
              DropPlaceholders.call(apply: true)
            end
          end
        end

        test "a second apply finds nothing to do" do
          DropPlaceholders.call(apply: true)
          result = DropPlaceholders.call(apply: true)

          assert_empty result.data[:book_ids]
          assert_equal 0, result.data[:links_removed]
        end
      end
    end
  end
end
