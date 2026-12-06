require "test_helper"

module Api
  module V1
    module Admin
      module Books
        class BookCoversControllerTest < ActionDispatch::IntegrationTest
          URL = "https://example.com/new-cover.jpg"

          setup do
            host! "dev-new.thegreatestbooks.org"
            @book = books_books(:war_and_peace)
            @book.images.destroy_all
          end

          def json = response.parsed_body.deep_symbolize_keys

          def bytes(width, height, ext = ".jpg") = Vips::Image.black(width, height).write_to_buffer(ext)

          def stub_download(data, url: URL, content_type: "image/jpeg")
            file = Tempfile.new("cover")
            file.binmode
            file.write(data)
            file.rewind
            file.define_singleton_method(:content_type) { content_type }
            file.define_singleton_method(:original_filename) { "cover.jpg" }
            ::Services::Books::Covers::SafeDownload.stubs(:call).with(url).returns(file)
          end

          def existing_cover(width:, source: "amazon", url: nil)
            image = @book.images.build(primary: true, metadata: {"source" => source, "source_url" => url}.compact)
            image.file.attach(io: StringIO.new(bytes(width, width * 3 / 2)), filename: "old.jpg", content_type: "image/jpeg",
              metadata: {"width" => width, "height" => width * 3 / 2, "identified" => true, "analyzed" => true})
            image.save!
            image
          end

          def write_token
            @write_token ||= begin
              user = User.create!(email: "cover-editor@example.com", name: "Cover Editor")
              user.domain_roles.create!(domain: :books, permission_level: :editor)
              ::Services::Api::Tokens.generate(user: user, name: "writer", scopes: ["books:admin:write"], expires_at: 30.days.from_now).data[:secret]
            end
          end

          def post_cover(body, id: @book.id, token: write_token)
            post "/api/v1/admin/books/#{id}/cover", params: body, as: :json, headers: bearer(token)
          end

          test "sets the cover, keeps the replaced one as a non-primary image and writes a ledger row" do
            old = existing_cover(width: 300)
            stub_download(bytes(400, 600))

            assert_difference -> { @book.enrichments.where(kind: "books.cover").count }, 1 do
              post_cover({image_url: URL, source_page_url: "https://example.com/page"})
            end

            assert_api_response_conform(status: 201, api: :admin)
            data = json[:data]
            new_image = @book.images.primary.sole
            assert_equal [@book.id, new_image.id, 400, 600, "admin_mcp", old.id],
              data.values_at(:book_id, :image_id, :width, :height, :source, :replaced_image_id)
            assert_equal "admin_mcp", new_image.metadata["source"]
            assert_equal "https://example.com/page", new_image.metadata["source_page_url"]
            assert_equal [false], [old.reload.primary]
            row = @book.enrichments.where(kind: "books.cover").order(:id).last
            assert_equal %w[agent admin_mcp], [row.mode, row.provider]
            assert_equal old.id, row.facts["replaced_image_id"]
          end

          test "the url already in use as a small automatic cover is 200 and the cover becomes protected" do
            image = existing_cover(width: 120, source: "goodreads", url: URL)
            ::Services::Books::Covers::SafeDownload.expects(:call).never

            post_cover({image_url: URL})

            assert_api_response_conform(status: 200, api: :admin)
            assert_equal "admin_mcp", json[:data][:source]
            assert_equal "admin_mcp", image.reload.metadata["source"]
            assert_not ::Services::Books::Covers::Rules.upgradeable?(image)
          end

          test "the same image URL again is 200 with the existing image and no new image" do
            stub_download(bytes(400, 600))
            post_cover({image_url: URL})
            assert_response :created
            image = @book.images.primary.sole

            assert_no_difference -> { @book.images.count } do
              post_cover({image_url: URL})
            end

            assert_api_response_conform(status: 200, api: :admin)
            assert_equal image.id, json[:data][:image_id]
          end

          test "a 60x40 image is refused with its reason and nothing changes" do
            stub_download(bytes(60, 40, ".gif"), content_type: "image/gif")

            assert_no_difference -> { @book.images.count } do
              post_cover({image_url: URL})
            end

            assert_api_response_conform(status: 422, api: :admin)
            assert_match(/too_small/, json[:detail])
          end

          test "a failed download is a 422" do
            ::Services::Books::Covers::SafeDownload.stubs(:call).raises(::Services::Books::Covers::SafeDownload::Error.new("download_failed"))

            post_cover({image_url: URL})

            assert_api_response_conform(status: 422, api: :admin)
            assert_match(/download_failed/, json[:detail])
          end

          test "an unknown book is 404" do
            post_cover({image_url: URL}, id: 999_999_999)
            assert_api_response_conform(status: 404, api: :admin)
          end

          test "an unknown field is a 400" do
            ::Services::Books::Covers::SafeDownload.expects(:call).never
            post_cover({image_url: URL, primary: true})
            assert_api_response_conform(status: 400, api: :admin)
          end

          test "a non-http URL is a 400" do
            ::Services::Books::Covers::SafeDownload.expects(:call).never
            post_cover({image_url: "ftp://example.com/c.jpg"})
            assert_api_response_conform(status: 400, api: :admin)
          end

          test "a missing image_url or a non-http source_page_url is a 400" do
            post_cover({source_page_url: "https://example.com/p"})
            assert_response :bad_request
            post_cover({image_url: URL, source_page_url: "ftp://x"})
            assert_response :bad_request
          end

          test "a read-only token is 403" do
            post_cover({image_url: URL}, token: ApiTokenSecrets::ADMIN_READ)
            assert_api_response_conform(status: 403, api: :admin)
          end

          test "an owner the policy may not let change the book is refused" do
            token = write_token
            ::Books::BookPolicy.any_instance.stubs(:update?).returns(false)
            ::Services::Books::Covers::SafeDownload.expects(:call).never

            post_cover({image_url: URL}, token: token)

            assert_api_response_conform(status: 403, api: :admin)
          end
        end
      end
    end
  end
end
