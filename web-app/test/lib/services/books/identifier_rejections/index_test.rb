# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module IdentifierRejections
      class IndexTest < ActiveSupport::TestCase
        setup do
          @book = books_books(:war_and_peace)
          @edition = ::Books::Edition.create!(book: @book, title: "Edition")
          ::Books::IdentifierRejection.create!(
            book: @book, family: :isbn, value: "9780544273443",
            note: "wrong book", rejected_by: users(:admin_user), removed_rows: []
          )
        end

        test "answers for a book and for an edition of that book" do
          index = Index.load
          assert index.rejected?(identifiable_type: "Books::Book", identifiable_id: @book.id, identifier_type: "books_work_isbn13", value: "9780544273443")
          assert index.rejected?(identifiable_type: "Books::Edition", identifiable_id: @edition.id, identifier_type: :books_edition_isbn10, value: "0544273443")
        end

        test "is false for another value, another book, and non-book holders" do
          index = Index.load
          refute index.rejected?(identifiable_type: "Books::Book", identifiable_id: @book.id, identifier_type: "books_work_isbn13", value: "9780062662637")
          refute index.rejected?(identifiable_type: "Books::Book", identifiable_id: @book.id + 999_999, identifier_type: "books_work_isbn13", value: "9780544273443")
          refute index.rejected?(identifiable_type: "Books::Author", identifiable_id: @book.id, identifier_type: "books_author_viaf", value: "9780544273443")
        end

        test "loads in two queries" do
          queries = 0
          counter = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" }
          ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { Index.load }
          assert_equal 2, queries
        end
      end
    end
  end
end
