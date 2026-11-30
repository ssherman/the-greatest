require "test_helper"

module Services
  module Books
    module IdentifierRejections
      class CheckTest < ActiveSupport::TestCase
        setup do
          @book = books_books(:war_and_peace)
          @rejection = ::Books::IdentifierRejection.create!(
            book: @book, family: :isbn, value: "9780544273443",
            note: "Tolkien's ISBN", rejected_by: users(:admin_user), removed_rows: []
          )
        end

        test "rejected? matches every form" do
          check = Check.new(@book)
          assert check.rejected?("books_edition_isbn10", "0544273443")
          assert check.rejected?("books_work_asin", "0544273443")
          refute check.rejected?("books_work_isbn13", "9780062662637")
        end

        test "rejected? is false for a type with no key" do
          refute Check.new(@book).rejected?("books_author_viaf", "1")
        end

        test "partition keeps the good pairs" do
          kept, rejected = Check.new(@book).partition([["books_work_isbn10", "0544273443"], ["books_work_isbn10", "0062662635"]])
          assert_equal [["books_work_isbn10", "0062662635"]], kept
          assert_equal [["books_work_isbn10", "0544273443"]], rejected
        end

        test "rejection_for returns the covering rejection or nil" do
          check = Check.new(@book)
          assert_equal @rejection, check.rejection_for("books_edition_ean13", "9780544273443")
          assert_nil check.rejection_for("books_edition_ean13", "9780062662637")
        end

        test "loads the rejections in one query" do
          check = Check.new(@book)
          queries = 0
          counter = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" }
          ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
            check.rejected?("books_work_isbn13", "9780544273443")
            check.rejected?("books_work_isbn13", "9780062662637")
            check.partition([["books_work_asin", "0544273443"]])
          end
          assert_equal 1, queries
        end

        test "for resolves an edition to its book" do
          assert Check.for(books_editions(:wp_maude)).rejected?("books_edition_isbn13", "9780544273443")
        end

        test "for a book" do
          assert Check.for(@book).rejected?("books_work_isbn13", "9780544273443")
        end

        test "for anything else is nil" do
          assert_nil Check.for(books_authors(:tolstoy))
          assert_nil Check.for(nil)
        end

        test "a rejection on one book does not touch another" do
          refute Check.new(books_books(:crime_and_punishment)).rejected?("books_work_isbn13", "9780544273443")
        end
      end
    end
  end
end
