# frozen_string_literal: true

require "test_helper"

module Search
  module Books
    module Search
      class BookGeneralTest < ActiveSupport::TestCase
        def setup
          cleanup_test_index
          ::Search::Books::BookIndex.create_index
        end

        def teardown
          cleanup_test_index
        end

        test "call returns empty array for blank text" do
          assert_equal [], ::Search::Books::Search::BookGeneral.call("")
          assert_equal [], ::Search::Books::Search::BookGeneral.call(nil)
        end

        test "call finds books by title" do
          book = books_books(:war_and_peace)
          ::Search::Books::BookIndex.index(book)
          sleep(0.1)

          results = ::Search::Books::Search::BookGeneral.call("War and Peace")

          assert_equal 1, results.size
          assert_equal book.id.to_s, results[0][:id]
          assert results[0][:score] > 0
          assert_equal "War and Peace", results[0][:source]["title"]
        end

        test "call finds books by author name" do
          book = books_books(:war_and_peace)
          ::Search::Books::BookIndex.index(book)
          sleep(0.1)

          results = ::Search::Books::Search::BookGeneral.call("Tolstoy")

          assert_equal 1, results.size
          assert_equal book.id.to_s, results[0][:id]
        end

        test "call finds books by alternate title" do
          book = books_books(:war_and_peace)
          ::Search::Books::BookIndex.index(book)
          sleep(0.1)

          results = ::Search::Books::Search::BookGeneral.call("Voyna i mir")

          assert_equal 1, results.size
          assert_equal book.id.to_s, results[0][:id]
        end

        test "call excludes collection books" do
          standalone = books_books(:of_mice_and_men)
          collection = books_books(:combo_steinbeck)
          ::Search::Books::BookIndex.index(standalone)
          ::Search::Books::BookIndex.index(collection)
          sleep(0.1)

          results = ::Search::Books::Search::BookGeneral.call("Of Mice and Men")
          ids = results.map { |r| r[:id] }

          assert_includes ids, standalone.id.to_s
          assert_not_includes ids, collection.id.to_s
        end

        test "call includes collection books when book_kind is nil" do
          standalone = books_books(:of_mice_and_men)
          collection = books_books(:combo_steinbeck)
          ::Search::Books::BookIndex.index(standalone)
          ::Search::Books::BookIndex.index(collection)
          sleep(0.1)

          results = ::Search::Books::Search::BookGeneral.call("Of Mice and Men", book_kind: nil)
          ids = results.map { |r| r[:id] }

          assert_includes ids, collection.id.to_s
        end

        test "call respects custom options" do
          book = books_books(:crime_and_punishment)
          ::Search::Books::BookIndex.index(book)
          sleep(0.1)

          results = ::Search::Books::Search::BookGeneral.call("Crime and Punishment", {
            size: 1,
            from: 0,
            min_score: 0.5
          })

          assert_equal 1, results.size
          assert_equal book.id.to_s, results[0][:id]
        end

        def index_doc(id, attrs = {})
          ::Search::Base::Search.client.index(
            index: ::Search::Books::BookIndex.index_name,
            id: id,
            body: {title: "Book #{id}", book_kind: "standalone", author_names: [], alternate_titles: []}.merge(attrs),
            refresh: true
          )
        end

        test "call leaves out provisional books" do
          index_doc(1, title: "Quiet Harbour", provisional: false)
          index_doc(2, title: "Quiet Harbour", provisional: true)

          ids = ::Search::Books::Search::BookGeneral.call("Quiet Harbour").map { |hit| hit[:id] }

          assert_equal ["1"], ids
        end

        test "call includes provisional books when asked" do
          index_doc(2, title: "Quiet Harbour", provisional: true)

          ids = ::Search::Books::Search::BookGeneral.call("Quiet Harbour", include_provisional: true).map { |hit| hit[:id] }

          assert_equal ["2"], ids
        end

        test "a document with no provisional field is still found" do
          index_doc(3, title: "Quiet Harbour")

          ids = ::Search::Books::Search::BookGeneral.call("Quiet Harbour").map { |hit| hit[:id] }

          assert_equal ["3"], ids
        end

        test "a query split between title and author finds the book" do
          index_doc(1, title: "Howl and Other Poems", author_names: ["Allen Ginsberg"])
          index_doc(2, title: "Aullido", author_names: ["Allen Ginsberg"], alternate_titles: ["Howl"])
          index_doc(3, title: "Howl's Moving Castle", author_names: ["Diana Wynne Jones"], alternate_titles: ["Il castello errante di Howl"])

          ids = ::Search::Books::Search::BookGeneral.call("Howl Ginsberg").map { |hit| hit[:id] }

          assert_equal "1", ids.first
        end

        test "the author can come before the title" do
          index_doc(1, title: "Beloved", author_names: ["Toni Morrison"])
          index_doc(2, title: "Song of Solomon", author_names: ["Toni Morrison"])

          ids = ::Search::Books::Search::BookGeneral.call("Toni Morrison Beloved").map { |hit| hit[:id] }

          assert_equal "1", ids.first
        end

        test "every word of a split query must appear in the title or the author" do
          index_doc(1, title: "Howl and Other Poems", author_names: ["Allen Ginsberg"])

          ids = ::Search::Books::Search::BookGeneral.call("Howl Tolstoy").map { |hit| hit[:id] }

          assert_not_includes ids, "1"
        end

        test "a ranked book comes before an unranked book of the same title" do
          index_doc(1, title: "Fahrenheit 451", author_names: ["Tim Hamilton"])
          index_doc(2, title: "Fahrenheit 451", author_names: ["Ray Bradbury"], ranked_position: 199)

          ids = ::Search::Books::Search::BookGeneral.call("Fahrenheit 451").map { |hit| hit[:id] }

          assert_equal ["2", "1"], ids
        end

        test "the author still finds the unranked book of a ranked title" do
          index_doc(1, title: "Fahrenheit 451", author_names: ["Tim Hamilton"])
          index_doc(2, title: "Fahrenheit 451", author_names: ["Ray Bradbury"], ranked_position: 199)

          ids = ::Search::Books::Search::BookGeneral.call("Fahrenheit 451 Tim Hamilton").map { |hit| hit[:id] }

          assert_equal "1", ids.first
        end

        test "a better rank gets a bigger boost" do
          index_doc(1, title: "Summer", ranked_position: 15_000)
          index_doc(2, title: "Summer", ranked_position: 40)

          ids = ::Search::Books::Search::BookGeneral.call("Summer").map { |hit| hit[:id] }

          assert_equal ["2", "1"], ids
        end

        test "the rank boost does not outweigh a better text match" do
          index_doc(1, title: "The Outsider", ranked_position: 5)
          index_doc(2, title: "Outsider Art", author_names: ["Jane Doe"])

          ids = ::Search::Books::Search::BookGeneral.call("Outsider Art").map { |hit| hit[:id] }

          assert_equal "2", ids.first
        end

        private

        def cleanup_test_index
          ::Search::Books::BookIndex.delete_index
        rescue OpenSearch::Transport::Transport::Errors::NotFound
        end
      end
    end
  end
end
