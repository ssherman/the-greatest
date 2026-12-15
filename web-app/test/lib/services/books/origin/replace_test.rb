# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module Origin
      class ReplaceTest < ActiveSupport::TestCase
        setup do
          @english = ::Books::Country.find_or_create_by!(name: "English")
          @french = books_countries(:french)
          @book = ::Books::Book.create!(title: "Two Origins", first_published_year: 1900, original_language: languages(:english))
          @book.countries << @english
          @book.countries << @french
        end

        test "replaces two origins with one and reports both sides" do
          result = Replace.call(book: @book, country: @french)

          assert result.success?
          assert_equal({previous: %w[English French], current: "French", changed: true}, result.data)
          assert_equal ["French"], @book.reload.countries.map(&:name)
        end

        test "removing an origin lowers that country's book_count" do
          assert_difference -> { @english.reload.book_count }, -1 do
            Replace.call(book: @book, country: @french)
          end
        end

        test "repeating the call changes nothing and queues no reindex" do
          Replace.call(book: @book, country: @french)

          assert_no_difference -> { SearchIndexRequest.count } do
            result = Replace.call(book: @book, country: @french)
            assert_equal({previous: ["French"], current: "French", changed: false}, result.data)
          end
        end

        test "a change queues one reindex for the book" do
          assert_difference -> { SearchIndexRequest.where(parent: @book, action: :index_item).count }, 1 do
            Replace.call(book: @book, country: @french)
          end
        end

        test "a book with no origin gets one" do
          @book.book_countries.destroy_all
          result = Replace.call(book: @book.reload, country: @french)

          assert_equal({previous: [], current: "French", changed: true}, result.data)
        end
      end
    end
  end
end
