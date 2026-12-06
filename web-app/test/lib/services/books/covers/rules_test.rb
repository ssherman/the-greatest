require "test_helper"

module Services
  module Books
    module Covers
      class RulesTest < ActiveSupport::TestCase
        def add_cover(book, width:, source:, primary: true)
          image = book.images.build(primary: primary, metadata: {"source" => source})
          blob_metadata = {"identified" => true, "analyzed" => true}
          blob_metadata["width"] = width if width
          image.file.attach(io: StringIO.new(Vips::Image.black(10, 10).write_to_buffer(".jpg")),
            filename: "c.jpg", content_type: "image/jpeg", metadata: blob_metadata)
          image.save!
          image
        end

        test "acceptable? refuses small and oddly shaped images" do
          assert_not Rules.acceptable?(width: 60, height: 40)
          assert_not Rules.acceptable?(width: 110, height: 1)
          assert_not Rules.acceptable?(width: 100, height: 500)
          assert_not Rules.acceptable?(width: 79, height: 120)
          assert Rules.acceptable?(width: 80, height: 120)
          assert Rules.acceptable?(width: 300, height: 450)
          assert Rules.acceptable?(width: 300, height: 300)
        end

        test "refusal_reason names the failing rule" do
          assert_equal "too_small", Rules.refusal_reason(width: 60, height: 40)
          assert_equal "too_small", Rules.refusal_reason(width: 110, height: 1)
          assert_equal "bad_shape", Rules.refusal_reason(width: 100, height: 500)
          assert_nil Rules.refusal_reason(width: 300, height: 450)
        end

        test "upgradeable? is true only for a small cover from an unprotected source" do
          book = books_books(:war_and_peace)

          assert Rules.upgradeable?(add_cover(book, width: 120, source: "goodreads"))
          assert_not Rules.upgradeable?(add_cover(book, width: 120, source: "admin"))
          assert_not Rules.upgradeable?(add_cover(book, width: 120, source: "admin_mcp"))
          assert_not Rules.upgradeable?(add_cover(book, width: 200, source: "amazon"))
          assert_not Rules.upgradeable?(add_cover(book, width: nil, source: "amazon"))
          assert_not Rules.upgradeable?(nil)
        end

        test "width_of reads the blob metadata" do
          assert_equal 120, Rules.width_of(add_cover(books_books(:war_and_peace), width: 120, source: "amazon"))
          assert_nil Rules.width_of(nil)
        end

        test "needs_cover_sql selects books with no usable cover" do
          bare = books_books(:war_and_peace)
          small = books_books(:crime_and_punishment)
          big = books_books(:got)
          protected_small = books_books(:clash)
          unknown = books_books(:of_mice_and_men)
          add_cover(small, width: 120, source: "amazon")
          add_cover(big, width: 300, source: "amazon")
          add_cover(protected_small, width: 120, source: "admin")
          add_cover(unknown, width: nil, source: "amazon")

          ids = ::Books::Book.where(Rules.needs_cover_sql).pluck(:id)

          assert_includes ids, bare.id
          assert_includes ids, small.id
          assert_not_includes ids, big.id
          assert_not_includes ids, protected_small.id
          assert_not_includes ids, unknown.id
        end
      end
    end
  end
end
