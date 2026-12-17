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

        test "no ids, no work" do
          assert_equal({}, GoodreadsWorks.by_work([]))
        end
      end
    end
  end
end
