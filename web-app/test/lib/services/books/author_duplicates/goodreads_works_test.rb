# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module AuthorDuplicates
      class GoodreadsWorksTest < ActiveSupport::TestCase
        def book(title, goodreads_id)
          ::Books::Book.create!(title: title).tap do |b|
            ::Identifier.create!(identifiable: b, identifier_type: :books_work_goodreads_id, value: goodreads_id)
          end
        end

        def page(goodreads_book_id, best_book_id)
          ::Books::GoodreadsPage.create!(goodreads_book_id: goodreads_book_id, best_book_id: best_book_id, source: :fetched,
            outcome: :found, fetched_at: Time.current)
        end

        test "books whose pages share a best book are one work" do
          a = book("One", "9001")
          b = book("Two", "9002")
          page(9001, 46132)
          page(9002, 46132)

          assert_equal({46132 => [a.id, b.id]}, GoodreadsWorks.by_work([a.id, b.id]).transform_values(&:sort))
        end

        test "a book holding the best book's own id joins it without a page" do
          a = book("One", "9001")
          b = book("Two", "46132")
          page(9001, 46132)

          assert_equal({46132 => [a.id, b.id]}, GoodreadsWorks.by_work([a.id, b.id]).transform_values(&:sort))
        end

        test "a book whose page names no best book still belongs to the work of its own id" do
          a = book("One", "9001")
          b = book("Two", "46132")
          page(9001, 46132)
          page(46132, nil)

          assert_equal({46132 => [a.id, b.id]}, GoodreadsWorks.by_work([a.id, b.id]).transform_values(&:sort))
        end

        test "pages without a best book and different ids give nothing" do
          a = book("One", "9001")
          b = book("Two", "9002")
          page(9001, nil)
          page(9002, nil)

          assert_equal({}, GoodreadsWorks.by_work([a.id, b.id]))
        end

        test "a work holding one book is not returned" do
          a = book("One", "9001")
          page(9001, 46132)

          assert_equal({}, GoodreadsWorks.by_work([a.id]))
        end

        test "an id that is not a number is ignored" do
          a = book("One", "not-a-number")
          b = book("Two", "9002")
          page(9002, 46132)

          assert_equal({}, GoodreadsWorks.by_work([a.id, b.id]))
        end

        def authored(title, goodreads_id, *authors, subtitle: nil, **attrs)
          book(title, goodreads_id).tap do |b|
            b.update!(subtitle: subtitle, **attrs)
            authors.each_with_index { |a, i| ::Books::BookAuthor.create!(book: b, author: a, position: i + 1) }
          end
        end

        def pairs = GoodreadsWorks.pairs_without_shared_author

        test "two books of one work with no author in common are a pair" do
          a = authored("Dune", "9001", ::Books::Author.create!(name: "Frank Herbert"))
          b = authored("Dune", "9002", ::Books::Author.create!(name: "F. Herbert"))
          page(9001, 46132)
          page(9002, 46132)

          assert_equal [[a.id, b.id].sort], pairs.map(&:sort)
        end

        test "one author in common is not a pair" do
          shared = ::Books::Author.create!(name: "Frank Herbert")
          authored("Dune", "9001", shared)
          authored("Dune", "9002", shared, ::Books::Author.create!(name: "Illustrator"))
          page(9001, 46132)
          page(9002, 46132)

          assert_empty pairs
        end

        test "a pair the derivative-work rule calls different is left out" do
          authored("Watership Down", "9001", ::Books::Author.create!(name: "Richard Adams"))
          authored("Watership Down", "9002", ::Books::Author.create!(name: "R. Adams"), subtitle: "The Graphic Novel")
          page(9001, 46132)
          page(9002, 46132)

          assert_empty pairs
        end

        test "provisional books are left out" do
          authored("Dune", "9001", ::Books::Author.create!(name: "Frank Herbert"))
          authored("Dune", "9002", ::Books::Author.create!(name: "F. Herbert"), provisional: true)
          page(9001, 46132)
          page(9002, 46132)

          assert_empty pairs
        end

        test "books being rebuilt are left out" do
          authored("Dune", "9001", ::Books::Author.create!(name: "Frank Herbert"))
          b = authored("Dune", "9002", ::Books::Author.create!(name: "F. Herbert"))
          page(9001, 46132)
          page(9002, 46132)
          Services::DuplicateCandidates::BeingRebuilt.stubs(:book_ids_relation).returns(::Books::Book.where(id: b.id).select(:id))

          assert_empty pairs
        end

        test "a being-rebuilt verdict with no book id does not hide every book" do
          a = authored("Dune", "9001", ::Books::Author.create!(name: "Frank Herbert"))
          b = authored("Dune", "9002", ::Books::Author.create!(name: "F. Herbert"))
          page(9001, 46132)
          page(9002, 46132)
          verdict = ::Books::RepairVerdict.new(kind: :reimport_mixed, subject_key: "reimport:mixed:none", payload: {"title" => "x"}, decided_by: :rule, status: :approved)
          verdict.save!(validate: false)
          verdict.update_columns(payload: {"title" => "x"})

          assert_equal [[a.id, b.id].sort], pairs.map(&:sort)
        end

        test "a value that is not a number never reaches the cast" do
          authored("One", "not-a-number", ::Books::Author.create!(name: "A"))
          authored("Two", "9002", ::Books::Author.create!(name: "B"))
          page(9002, 46132)

          assert_empty pairs
        end

        test "agrees with by_work on what a work is" do
          a = authored("Alpha", "9001", ::Books::Author.create!(name: "A One"))
          b = authored("Beta", "9002", ::Books::Author.create!(name: "B Two"))
          c = authored("Gamma", "46132", ::Books::Author.create!(name: "C Three"))
          d = authored("Delta", "7001", ::Books::Author.create!(name: "D Four"))
          authored("Eps", "7002", ::Books::Author.create!(name: "E Five"))
          tabbed = authored("Zeta", "\t9001\n", ::Books::Author.create!(name: "Z Six"))
          page(9001, 46132)
          page(9002, 46132)
          page(7001, nil)
          page(7002, nil)
          ids = [a, b, c, d, tabbed].map(&:id)

          expected = GoodreadsWorks.by_work(ids).values.flat_map { |work| work.combination(2).map(&:sort) }.sort
          assert_equal 6, expected.size
          assert_equal expected, pairs.map(&:sort).sort
        end

        test "no ids, no work" do
          assert_equal({}, GoodreadsWorks.by_work([]))
        end
      end
    end
  end
end
