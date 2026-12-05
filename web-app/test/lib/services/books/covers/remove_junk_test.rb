require "test_helper"

module Services
  module Books
    module Covers
      class RemoveJunkTest < ActiveSupport::TestCase
        setup do
          @book = ::Books::Book.create!(title: "Junk Cover Book")
          @edition = @book.editions.create!(title: "Junk Edition", book_binding: :paperback, language: languages(:english), metadata: {})
          @junk_book_image = add_image(@book, 60, 40, ".gif", primary: true)
          @junk_edition_image = add_image(@edition, 110, 1, ".png", primary: true)
          @good_image = add_image(@book, 300, 450, ".jpg", primary: false)
          @unknown_image = add_image(@edition, nil, nil, ".jpg", primary: false)
        end

        def add_image(parent, width, height, ext, primary:)
          data = Vips::Image.black(width || 300, height || 450).write_to_buffer(ext)
          meta = {"identified" => true, "analyzed" => true}
          meta = meta.merge("width" => width, "height" => height) if width
          image = parent.images.build(primary: primary, metadata: {"source" => "amazon"})
          image.file.attach(io: StringIO.new(data), filename: "c#{ext}", content_type: Marcel::MimeType.for(StringIO.new(data)), metadata: meta)
          image.save!
          image
        end

        test "dry run counts the junk and destroys nothing" do
          result = RemoveJunk.call

          assert result.success?
          assert_equal({"60x40" => 1, "110x1" => 1}, result.data[:by_size])
          assert_equal 1, result.data[:unknown_dimensions]
          assert_equal 0, result.data[:destroyed]
          assert_equal({Time.current.strftime("%Y-%m") => 2}, result.data[:by_month])
          assert_equal 4, Image.where(id: [@junk_book_image, @junk_edition_image, @good_image, @unknown_image].map(&:id)).count
        end

        test "apply destroys exactly the junk images" do
          result = RemoveJunk.call(apply: true)

          assert_equal 2, result.data[:destroyed]
          assert_not Image.exists?(@junk_book_image.id)
          assert_not Image.exists?(@junk_edition_image.id)
          assert Image.exists?(@good_image.id)
          assert Image.exists?(@unknown_image.id)
        end

        test "limit caps how many are destroyed" do
          result = RemoveJunk.call(apply: true, limit: 1)

          assert_equal 1, result.data[:destroyed]
          assert_equal 1, Image.where(id: [@junk_book_image.id, @junk_edition_image.id]).count
        end
      end
    end
  end
end
