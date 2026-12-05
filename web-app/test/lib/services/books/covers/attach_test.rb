require "test_helper"

module Services
  module Books
    module Covers
      class AttachTest < ActiveSupport::TestCase
        URL = "https://example.com/cover.jpg"

        setup do
          @book = books_books(:war_and_peace)
        end

        def bytes(width, height, ext = ".jpg")
          Vips::Image.black(width, height).write_to_buffer(ext)
        end

        def stub_download(data, content_type: "image/jpeg", url: URL)
          file = Tempfile.new("cover")
          file.binmode
          file.write(data)
          file.rewind
          file.define_singleton_method(:content_type) { content_type }
          file.define_singleton_method(:original_filename) { "cover.jpg" }
          ::Services::Books::Covers::SafeDownload.stubs(:call).with(url).returns(file)
        end

        def existing_cover(target, width:, source: "amazon", url: nil)
          image = target.images.build(primary: true, metadata: {"source" => source, "source_url" => url}.compact)
          image.file.attach(io: StringIO.new(bytes(width, width * 3 / 2)), filename: "old.jpg", content_type: "image/jpeg",
            metadata: {"width" => width, "height" => width * 3 / 2, "identified" => true, "analyzed" => true})
          image.save!
          image
        end

        def attach(**args)
          Attach.call(target: @book, source: "goodreads", **args)
        end

        test "applies a 300x450 jpeg to a book with no cover" do
          stub_download(bytes(300, 450))

          result = attach(url: URL)

          assert result.success?
          assert_equal :applied, result.data[:outcome]
          assert_equal 1, @book.images.primary.count
          image = @book.images.primary.first
          assert_equal({"width" => 300, "height" => 450}, image.file.blob.metadata.slice("width", "height"))
          assert_equal "goodreads", image.metadata["source"]
          assert_equal URL, image.metadata["source_url"]
        end

        test "refuses the 60x40 gif" do
          stub_download(bytes(60, 40, ".gif"), content_type: "image/gif")

          result = attach(url: URL)

          assert_equal [:refused, "too_small"], [result.data[:outcome], result.data[:reason]]
          assert_equal 0, @book.images.count
        end

        test "refuses an html response without handing it to Vips" do
          stub_download("<html>login</html>", content_type: "text/html")
          Dimensions.expects(:call).never

          result = attach(url: URL)

          assert_equal [:refused, "bad_type"], [result.data[:outcome], result.data[:reason]]
          assert_equal 0, @book.images.count
        end

        test "refuses html that claims to be a jpeg" do
          stub_download("<html>login</html>", content_type: "image/jpeg")
          Dimensions.expects(:call).never

          assert_equal "bad_type", attach(url: URL).data[:reason]
        end

        test "refuses non-image bodies even when declared as a jpeg" do
          ["\n\n  <!doctype html><title>Forbidden</title>", "", "Access Denied"].each do |body|
            Dimensions.expects(:call).never
            stub_download(body, content_type: "image/jpeg")

            result = attach(url: URL)

            assert_equal [:refused, "bad_type"], [result.data[:outcome], result.data[:reason]]
          end
          assert_equal 0, @book.images.count
        end

        test "an upload failure is failed and leaves the existing cover alone" do
          old = existing_cover(@book, width: 120)
          stub_download(bytes(300, 450))
          ActiveStorage::Blob.any_instance.stubs(:upload_without_unfurling).raises(StandardError, "S3 unavailable")

          result = attach(url: URL)

          assert_not result.success?
          assert_equal :failed, result.data[:outcome]
          assert_includes result.data[:reason], "S3 unavailable"
          assert_equal [old.id], @book.images.primary.pluck(:id)
        end

        test "nothing_to_apply leaves no orphan blob" do
          existing_cover(@book, width: 300)
          stub_download(bytes(600, 900))

          assert_no_difference -> { ActiveStorage::Blob.count } do
            assert_equal :nothing_to_apply, attach(url: URL).data[:outcome]
          end
        end

        test "a big existing cover wins without a download or an upload" do
          existing_cover(@book, width: 300)
          ::Services::Books::Covers::SafeDownload.expects(:call).never
          ActiveStorage::Blob.expects(:create_and_upload!).never

          result = attach(url: URL)

          assert_equal [:nothing_to_apply, "existing_cover_kept"], [result.data[:outcome], result.data[:reason]]
        end

        test "a protected small cover wins without a download or an upload" do
          existing_cover(@book, width: 120, source: "admin")
          ::Services::Books::Covers::SafeDownload.expects(:call).never
          ActiveStorage::Blob.expects(:create_and_upload!).never

          assert_equal :nothing_to_apply, attach(url: URL).data[:outcome]
        end

        test "an upgradeable small cover still downloads" do
          existing_cover(@book, width: 120)
          ::Services::Books::Covers::SafeDownload.expects(:call).once.with(URL).returns(Tempfile.new("c").tap { |t|
            t.binmode
            t.write(bytes(300, 450))
            t.rewind
          })

          assert_equal :applied, attach(url: URL).data[:outcome]
        end

        test "a failed upload leaves no new blob row" do
          stub_download(bytes(300, 450))
          ActiveStorage::Blob.any_instance.stubs(:upload_without_unfurling).raises(StandardError, "S3 unavailable")

          result = nil
          assert_no_difference -> { ActiveStorage::Blob.count } do
            result = attach(url: URL)
          end

          assert_equal :failed, result.data[:outcome]
          assert_includes result.data[:reason], "S3 unavailable"
        end

        test "an unused blob is purged later so a storage error cannot escape" do
          existing_cover(@book, width: 120)
          stub_download(bytes(100, 150))
          ActiveStorage::Blob.any_instance.expects(:purge).never
          ActiveStorage::Blob.any_instance.expects(:purge_later).once

          assert_equal :nothing_to_apply, attach(url: URL).data[:outcome]
        end

        test "keeps a big cover" do
          original = existing_cover(@book, width: 300)
          stub_download(bytes(600, 900))

          result = attach(url: URL)

          assert_equal :nothing_to_apply, result.data[:outcome]
          assert_equal [original.id], @book.images.pluck(:id)
        end

        test "upgrades a small cover and destroys the old one" do
          old = existing_cover(@book, width: 120)
          stub_download(bytes(300, 450))

          result = attach(url: URL)

          assert_equal :applied, result.data[:outcome]
          assert_equal old.id, result.data[:replaced_image_id]
          assert_not Image.exists?(old.id)
          assert_equal 1, @book.images.primary.count
        end

        test "does not upgrade with a narrower image" do
          existing_cover(@book, width: 120)
          stub_download(bytes(100, 150))

          assert_equal :nothing_to_apply, attach(url: URL).data[:outcome]
        end

        test "never replaces a protected small cover" do
          existing_cover(@book, width: 120, source: "admin")
          stub_download(bytes(300, 450))

          assert_equal :nothing_to_apply, attach(url: URL).data[:outcome]
        end

        test "override replaces a big cover and keeps the old one as non-primary" do
          old = existing_cover(@book, width: 300)
          stub_download(bytes(400, 600))

          result = Attach.call(target: @book, source: "admin_mcp", url: URL, override: true)

          assert_equal :applied, result.data[:outcome]
          assert Image.exists?(old.id)
          assert_not old.reload.primary
          assert_equal 1, @book.images.primary.count
          assert_equal old.id, result.data[:replaced_image_id]
        end

        test "the same url twice is nothing_to_apply" do
          stub_download(bytes(300, 450))
          attach(url: URL)

          result = attach(url: URL)

          assert_equal :nothing_to_apply, result.data[:outcome]
          assert_equal 1, @book.images.count
        end

        test "an override with the url already in use takes the cover over, so a later automatic source cannot replace it" do
          existing_cover(@book, width: 120, source: "goodreads", url: URL)

          result = Attach.call(target: @book, source: "admin_mcp", url: URL, override: true)

          assert_equal [:nothing_to_apply, "same_url"], [result.data[:outcome], result.data[:reason]]
          assert_equal "admin_mcp", @book.images.primary.sole.metadata["source"]
          stub_download(bytes(400, 600), url: "https://example.com/other.jpg")
          later = attach(url: "https://example.com/other.jpg")
          assert_equal [:nothing_to_apply, "existing_cover_kept"], [later.data[:outcome], later.data[:reason]]
        end

        test "without an override the same url leaves the source alone" do
          existing_cover(@book, width: 120, source: "goodreads", url: URL)

          attach(url: URL)

          assert_equal "goodreads", @book.images.primary.sole.metadata["source"]
        end

        test "a download error is failed, not raised" do
          %w[too_large download_failed].each do |reason|
            SafeDownload.stubs(:call).raises(SafeDownload::Error.new(reason))

            result = attach(url: URL)

            assert_not result.success?
            assert_equal :failed, result.data[:outcome]
            assert_equal reason, result.data[:reason]
          end
          assert_equal 0, @book.images.count
        end

        test "an address the downloader refuses is a fixed-reason failure" do
          SafeDownload.stubs(:call).raises(SafeDownload::Error.new("blocked_address"))

          result = attach(url: URL)

          assert_equal [false, :failed, "blocked_address"], [result.success?, result.data[:outcome], result.data[:reason]]
        end

        test "io bytes are attached with extra metadata" do
          result = Attach.call(target: @book, source: "legacy_migration", io: StringIO.new(bytes(300, 450)),
            content_type: "image/jpeg", filename: "legacy.jpg", metadata: {"legacy_blob_key" => "k"})

          assert_equal :applied, result.data[:outcome]
          assert_equal ["legacy_migration", "k"], @book.images.primary.first.metadata.values_at("source", "legacy_blob_key")
        end

        test "from_image copies an edition cover onto the book" do
          edition = books_editions(:wp_maude)
          source_image = existing_cover(edition, width: 300)

          result = Attach.call(target: @book, source: "edition", from_image: source_image)

          assert_equal :applied, result.data[:outcome]
          copy = @book.images.primary.first
          assert_equal source_image.file.blob.checksum, copy.file.blob.checksum
          assert_equal "edition", copy.metadata["source"]
        end

        test "an edition target works" do
          edition = books_editions(:wp_maude)
          stub_download(bytes(300, 450))

          result = Attach.call(target: edition, source: "amazon_edition", url: URL)

          assert_equal :applied, result.data[:outcome]
          assert_equal 1, edition.images.primary.count
        end
      end
    end
  end
end
