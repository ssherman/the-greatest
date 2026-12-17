# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module AuthorDuplicates
      class BookListTest < ActiveSupport::TestCase
        include SqlCapture

        setup do
          @author = ::Books::Author.create!(name: "Virginia Quillwoolf")
        end

        def book(title, author: @author, **attrs)
          ::Books::Book.create!({title: title}.merge(attrs)).tap do |b|
            ::Books::BookAuthor.create!(book: b, author: author, position: 1)
          end
        end

        def rank(book, rank)
          config = ::Books::RankingConfiguration.default_primary || flunk("no default primary ranking configuration")
          ::RankedItem.create!(item: book, ranking_configuration: config, rank: rank, score: 1.0)
        end

        test "fields of an entry" do
          b = book("To the Lighthouse", subtitle: "A Novel", alternate_titles: ["Al faro"], first_published_year: 1927, book_kind: :collection)
          rank(b, 5)

          entry = BookList.call([@author.id]).find { |e| e.id == b.id }

          assert_equal ["To the Lighthouse", "A Novel", ["Al faro"], 1927, true, true],
            [entry.title, entry.subtitle, entry.alternate_titles, entry.year, entry.collection, entry.ranked]
        end

        test "provisional books are left out" do
          book("Held")
          book("Not held", provisional: true)

          assert_equal ["Held"], BookList.call([@author.id]).map(&:title)
        end

        test "books being rebuilt are left out" do
          kept = book("Kept")
          rebuilt = book("Rebuilt")
          Services::DuplicateCandidates::BeingRebuilt.stubs(:book_ids).returns(Set[rebuilt.id])

          assert_equal [kept.id], BookList.call([@author.id]).map(&:id)
        end

        test "ranked books come first by rank, then the rest by title" do
          zed = book("Zed")
          alpha = book("Alpha")
          low = book("Low rank")
          top = book("Top rank")
          rank(low, 9)
          rank(top, 2)

          assert_equal [top.id, low.id, alpha.id, zed.id], BookList.call([@author.id]).map(&:id)
        end

        test "a ranked item without a rank is not ranked" do
          b = book("Unranked")
          rank(b, nil)

          refute BookList.call([@author.id]).first.ranked
        end

        test "a book credited to both given authors appears once" do
          other = ::Books::Author.create!(name: "Other Quillwoolf")
          b = book("Shared")
          ::Books::BookAuthor.create!(book: b, author: other, position: 2)

          assert_equal [b.id], BookList.call([@author.id, other.id]).map(&:id)
        end

        test "books by other authors are not listed" do
          book("Mine")
          book("Theirs", author: ::Books::Author.create!(name: "Someone Else Quill"))

          assert_equal ["Mine"], BookList.call([@author.id]).map(&:title)
        end

        test "the query count does not grow with the number of books" do
          2.times { |n| rank(book("Few #{n}"), n + 1) }
          few = capture_sql { BookList.call([@author.id]) }.size
          10.times { |n| rank(book("Many #{n}"), n + 10) }
          many = capture_sql { BookList.call([@author.id]) }.size

          assert_equal few, many
        end
      end
    end
  end
end
