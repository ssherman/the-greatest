# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module AuthorDuplicates
      class HintsTest < ActiveSupport::TestCase
        def entry(id, title, subtitle: nil, alternate_titles: [])
          BookList::Entry.new(id: id, title: title, subtitle: subtitle, alternate_titles: alternate_titles, year: nil, collection: false, ranked: false)
        end

        def book(title)
          ::Books::Book.create!(title: title)
        end

        def entries_for(*books)
          books.map { |b| entry(b.id, b.title) }
        end

        test "titles agree on the title alone, ignoring case" do
          assert_equal [[1, 2]], Hints.titles([entry(1, "Mrs Dalloway"), entry(2, "MRS DALLOWAY"), entry(3, "Orlando")])
        end

        test "a title agrees with another book's title and subtitle together" do
          assert_equal [[1, 2]], Hints.titles([entry(1, "Lighthouse", subtitle: "A Novel"), entry(2, "Lighthouse: A Novel")])
        end

        test "an alternate title agrees with another book's title" do
          assert_equal [[1, 2]], Hints.titles([entry(1, "Al faro", alternate_titles: ["To the Lighthouse"]), entry(2, "To the Lighthouse")])
        end

        test "volumes do not count as a shared title" do
          assert_equal [], Hints.titles([entry(1, "Saga", subtitle: "Vol. 2"), entry(2, "Saga", subtitle: "Vol. 3")])
        end

        test "the same volume number is still a shared title" do
          assert_equal [[1, 2]], Hints.titles([entry(1, "Saga", subtitle: "Vol. 2"), entry(2, "Saga", subtitle: "Vol. 2")])
        end

        test "each distinct set of ids is returned once" do
          result = Hints.titles([entry(1, "Orlando", alternate_titles: ["Orlando: A Biography"]), entry(2, "Orlando", subtitle: "A Biography")])

          assert_equal [[1, 2]], result
        end

        test "a book alone is no hint" do
          assert_equal [], Hints.titles([entry(1, "Orlando"), entry(2, "The Waves")])
        end

        test "a shared value across the isbn and asin types is an isbn hint" do
          a = book("One")
          b = book("Two")
          c = book("Three")
          ::Identifier.create!(identifiable: a, identifier_type: :books_work_isbn13, value: "9780000000002")
          ::Identifier.create!(identifiable: b, identifier_type: :books_work_isbn13, value: "9780000000002")
          ::Identifier.create!(identifiable: b, identifier_type: :books_work_asin, value: "B000TEST01")
          ::Identifier.create!(identifiable: c, identifier_type: :books_work_asin, value: "B000TEST01")

          hints = Hints.for(entries_for(a, b, c))

          assert_equal [[a.id, b.id], [b.id, c.id]].sort, hints.isbn.map(&:sort).sort
        end

        test "ean13 and isbn10 count, other identifier types do not" do
          a = book("One")
          b = book("Two")
          ::Identifier.create!(identifiable: a, identifier_type: :books_work_ean13, value: "9780000000019")
          ::Identifier.create!(identifiable: b, identifier_type: :books_work_ean13, value: "9780000000019")
          ::Identifier.create!(identifiable: a, identifier_type: :books_work_oclc_id, value: "555")
          ::Identifier.create!(identifiable: b, identifier_type: :books_work_oclc_id, value: "555")
          c = book("Three")
          d = book("Four")
          ::Identifier.create!(identifiable: c, identifier_type: :books_work_isbn10, value: "0000000001")
          ::Identifier.create!(identifiable: d, identifier_type: :books_work_isbn10, value: "0000000001")

          assert_equal [[a.id, b.id], [c.id, d.id]], Hints.for(entries_for(a, b, c, d)).isbn.map(&:sort).sort
        end

        test "an isbn hint sees only the books in the list" do
          a = book("One")
          b = book("Two")
          outside = book("Outside")
          [a, b, outside].each { |x| ::Identifier.create!(identifiable: x, identifier_type: :books_work_isbn13, value: "9780000000026") }

          assert_equal [[a.id, b.id]], Hints.for(entries_for(a, b)).isbn.map(&:sort)
        end

        test "goodreads works are read through GoodreadsWorks" do
          a = book("One")
          b = book("Two")
          GoodreadsWorks.stubs(:by_work).with([a.id, b.id]).returns(46132 => [a.id, b.id])

          assert_equal [[a.id, b.id]], Hints.for(entries_for(a, b)).goodreads_work
        end

        test "between names the hints holding both books" do
          hints = Hints.new(title: [[1, 2]], isbn: [[1, 2, 3]], goodreads_work: [[2, 3]])

          assert_equal %w[title isbn], hints.between(1, 2)
          assert_equal %w[isbn goodreads_work], hints.between(2, 3)
          assert_equal [], hints.between(1, 9)
        end
      end
    end
  end
end
