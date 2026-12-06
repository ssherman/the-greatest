require "test_helper"

module Services
  module Books
    module Covers
      class EditionCoverTest < ActiveSupport::TestCase
        setup do
          @book = ::Books::Book.create!(title: "Edition Cover Book")
        end

        def edition(binding, popularity: nil)
          @book.editions.create!(title: "#{binding} ed", book_binding: binding, popularity: popularity, language: languages(:english), metadata: {})
        end

        def add_image(parent, width, height, primary: true)
          data = Vips::Image.black(width, height).write_to_buffer(".jpg")
          image = parent.images.build(primary: primary, metadata: {"source" => "amazon"})
          image.file.attach(io: StringIO.new(data), filename: "c.jpg", content_type: "image/jpeg",
            metadata: {"width" => width, "height" => height, "identified" => true, "analyzed" => true})
          image.save!
          image
        end

        test "copies the paperback image before the ebook image" do
          ebook = edition(:ebook)
          paperback = edition(:paperback)
          add_image(ebook, 400, 600)
          add_image(paperback, 300, 450)

          result = EditionCover.call(book: @book)

          assert_equal :applied, result.data[:outcome]
          assert_equal "paperback", result.data[:attempts].first[:binding]
          assert_equal paperback.id, result.data[:attempts].first[:edition_id]
          cover = @book.images.primary.first
          assert_equal "edition", cover.metadata["source"]
          assert_equal 300, cover.file.blob.metadata["width"]
          assert_equal result.data[:image], cover
        end

        test "within a binding the lowest popularity goes first and nil last" do
          nil_pop = edition(:hardcover)
          low = edition(:hardcover, popularity: 5)
          high = edition(:hardcover, popularity: 50)
          [nil_pop, low, high].each { |e| add_image(e, 300, 450) }

          result = EditionCover.call(book: @book)

          assert_equal low.id, result.data[:attempts].first[:edition_id]
        end

        test "refuses when the only edition image is too small" do
          small = edition(:paperback)
          add_image(small, 60, 40)

          result = EditionCover.call(book: @book)

          assert_equal :refused, result.data[:outcome]
          assert_equal 1, result.data[:attempts].size
          assert_equal [small.id, "paperback", :refused, "too_small"],
            result.data[:attempts].first.values_at(:edition_id, :binding, :outcome, :reason)
          assert_equal 0, @book.images.count
        end

        test "moves past a refused image to the next edition" do
          bad = edition(:hardcover)
          good = edition(:ebook)
          add_image(bad, 60, 40)
          add_image(good, 300, 450)

          result = EditionCover.call(book: @book)

          assert_equal :applied, result.data[:outcome]
          assert_equal [:refused, :applied], result.data[:attempts].map { |a| a[:outcome] }
        end

        test "keeps an existing 300px cover" do
          add_image(@book, 300, 450)
          add_image(edition(:paperback), 400, 600)

          result = EditionCover.call(book: @book)

          assert_equal :nothing_to_apply, result.data[:outcome]
          assert_equal 1, @book.images.count
        end

        test "keeps walking past an image that does not beat a small cover until one does" do
          add_image(@book, 100, 150)
          add_image(edition(:hardcover), 90, 135)
          add_image(edition(:paperback), 400, 600)

          result = EditionCover.call(book: @book)

          assert_equal :applied, result.data[:outcome]
          assert_equal [:nothing_to_apply, :applied], result.data[:attempts].map { |a| a[:outcome] }
          assert_equal 400, @book.images.primary.first.file.blob.metadata["width"]
        end

        test "stops at the first nothing_to_apply once the cover is no longer upgradeable" do
          add_image(@book, 300, 450)
          add_image(edition(:hardcover), 400, 600)
          add_image(edition(:paperback), 400, 600)

          result = EditionCover.call(book: @book)

          assert_equal :nothing_to_apply, result.data[:outcome]
          assert_equal 1, result.data[:attempts].size
        end

        test "a coverless book walks on past an applied small image to a larger one" do
          add_image(edition(:hardcover), 120, 180)
          add_image(edition(:paperback), 400, 600)

          result = EditionCover.call(book: @book)

          assert_equal :applied, result.data[:outcome]
          assert_equal [:applied, :applied], result.data[:attempts].map { |a| a[:outcome] }
          assert_equal [400], @book.images.map { |i| i.file.blob.metadata["width"] }
          assert_equal @book.images.primary.first, result.data[:image]
        end

        test "a walk that applies a small image and then finds nothing better is still applied" do
          add_image(edition(:hardcover), 120, 180)
          add_image(edition(:paperback), 90, 135)

          result = EditionCover.call(book: @book)

          assert_equal :applied, result.data[:outcome]
          assert_equal [:applied, :nothing_to_apply], result.data[:attempts].map { |a| a[:outcome] }
          assert_equal [120], @book.images.map { |i| i.file.blob.metadata["width"] }
        end

        test "a book with no edition images has nothing to apply" do
          edition(:paperback)

          result = EditionCover.call(book: @book)

          assert_equal :nothing_to_apply, result.data[:outcome]
          assert_empty result.data[:attempts]
        end
      end
    end
  end
end
