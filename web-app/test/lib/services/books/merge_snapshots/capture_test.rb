require "test_helper"

module Services
  module Books
    module MergeSnapshots
      class CaptureTest < ActiveSupport::TestCase
        setup do
          @book = books_books(:war_and_peace)
        end

        test "rows returns the record's rows keyed by table" do
          result = Capture.rows(Scopes.source("Books::Book"), id: @book.id, type: "Books::Book")

          assert_equal [@book.id], result["books_books"].map { |row| row["id"] }
          assert_equal ::Books::BookAuthor.where(book_id: @book.id).order(:id).pluck(:id), result["books_book_authors"].map { |row| row["id"] }
        end

        test "rows omits empty tables" do
          result = Capture.rows(Scopes.source("Books::Book"), id: @book.id, type: "Books::Book")

          assert_not_includes result.keys, "books_verifications"
          assert result.values.all?(&:any?)
        end

        test "rows lists a row once when two entries reach it" do
          other = books_books(:crime_and_punishment)
          relationship = ::Books::BookRelationship.create!(book: @book, related_book: other, relation_type: ::Books::BookRelationship.relation_types.keys.first)

          result = Capture.rows(Scopes.source("Books::Book"), id: @book.id, type: "Books::Book")
          assert_equal [relationship.id], result["books_book_relationships"].map { |row| row["id"] }

          both = Capture.rows(Scopes.source("Books::Book"), id: other.id, type: "Books::Book")
          assert_equal [relationship.id], both["books_book_relationships"].map { |row| row["id"] }
        end

        test "rows follows a table reached through its parent" do
          result = Capture.rows(Scopes.source("Books::Book"), id: @book.id, type: "Books::Book")

          assert_equal Correction.where(correctable: @book).pluck(:id).sort, result["corrections"].map { |row| row["id"] }
          assert_equal CorrectionField.where(correction_id: result["corrections"].map { |row| row["id"] }).pluck(:id).sort,
            result["correction_fields"].map { |row| row["id"] }
        end

        test "an author's rows are captured the same way" do
          author = books_authors(:tolstoy)
          result = Capture.rows(Scopes.source("Books::Author"), id: author.id, type: "Books::Author")

          assert_equal [author.id], result["books_authors"].map { |row| row["id"] }
          assert_equal ::Books::BookAuthor.where(author_id: author.id).pluck(:id).sort, result["books_book_authors"].map { |row| row["id"] }
        end

        test "a jsonb and an array column round-trip unchanged" do
          pair = duplicate_candidates(:books_pending_pair)

          book_row = Capture.rows(Scopes.source("Books::Book"), id: @book.id, type: "Books::Book")["books_books"].first
          assert_equal ["Voyna i mir"], book_row["alternate_titles"]
          assert_equal @book.alternate_titles.as_json, book_row["alternate_titles"]

          pair_rows = Capture.rows(Scopes.source("Books::Book"), id: pair.item_a_id, type: "Books::Book")["duplicate_candidates"]
          assert_equal [pair.id], pair_rows.map { |row| row["id"] }
          assert_equal pair.evidence.as_json, pair_rows.first["evidence"]
          assert_equal "Same author, similar titles; the sweep matched them.", pair_rows.first["evidence"]["reason"]
        end

        test "by_ids returns only the named rows" do
          authors = ::Books::BookAuthor.where(book_id: @book.id).pluck(:id)
          other_book = books_books(:crime_and_punishment)

          result = Capture.by_ids("books_books" => [@book.id], "books_book_authors" => authors, "books_editions" => [])

          assert_equal [@book.id], result["books_books"].map { |row| row["id"] }
          assert_equal authors.sort, result["books_book_authors"].map { |row| row["id"] }
          assert_not_includes result.keys, "books_editions"
          assert_not_includes result["books_books"].map { |row| row["id"] }, other_book.id
        end

        test "the survivor lists run for a book and for an author" do
          author = books_authors(:tolstoy)

          book_rows = Capture.rows(Scopes.survivor("Books::Book"), id: @book.id, type: "Books::Book")
          author_rows = Capture.rows(Scopes.survivor("Books::Author"), id: author.id, type: "Books::Author")

          assert_equal [@book.id], book_rows["books_books"].map { |row| row["id"] }
          assert_equal [author.id], author_rows["books_authors"].map { |row| row["id"] }
        end
      end
    end
  end
end
