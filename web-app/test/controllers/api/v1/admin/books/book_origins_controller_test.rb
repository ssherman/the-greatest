require "test_helper"

module Api
  module V1
    module Admin
      module Books
        class BookOriginsControllerTest < ActionDispatch::IntegrationTest
          setup do
            host! "dev-new.thegreatestbooks.org"
            @book = books_books(:war_and_peace)
            @english = ::Books::Country.find_or_create_by!(name: "English")
            @multiple = ::Books::Country.find_or_create_by!(name: "Multiple")
            @book.countries << @english
          end

          def json = response.parsed_body.deep_symbolize_keys

          def write_token
            @write_token ||= begin
              user = User.create!(email: "origin-editor@example.com", name: "Origin Editor")
              user.domain_roles.create!(domain: :books, permission_level: :editor)
              ::Services::Api::Tokens.generate(user: user, name: "writer", scopes: ["books:admin:write"], expires_at: 30.days.from_now).data[:secret]
            end
          end

          def post_origin(body, id: @book.id, token: write_token)
            post "/api/v1/admin/books/#{id}/origin", params: body, as: :json, headers: bearer(token)
          end

          def names = @book.reload.countries.map(&:name).sort

          test "replaces every origin with the named country" do
            post_origin({country: "Japanese"})

            assert_api_response_conform(status: 200, api: :admin)
            assert_equal({book_id: @book.id, previous: %w[English French], current: "Japanese", changed: true}, json[:data])
            assert_equal ["Japanese"], names
          end

          test "a slug in another case, or a padded name, resolves" do
            post_origin({country: "japanese"})
            assert_api_response_conform(status: 200, api: :admin)
            assert_equal "Japanese", json[:data][:current]

            post_origin({country: " French "})
            assert_api_response_conform(status: 200, api: :admin)
            assert_equal ["French"], names
          end

          test "a slug that differs from the lowercased name resolves" do
            ::Books::Country.create!(name: "Austro Hungarian", slug: "austro-hungarian")

            post_origin({country: "austro-hungarian"})

            assert_api_response_conform(status: 200, api: :admin)
            assert_equal "Austro Hungarian", json[:data][:current]
          end

          test "repeating the answer is 200 with changed false" do
            post_origin({country: "French"})
            post_origin({country: "French"})

            assert_api_response_conform(status: 200, api: :admin)
            assert_equal false, json[:data][:changed]
          end

          test "placeholders are accepted answers" do
            post_origin({country: "Unknown"})
            assert_api_response_conform(status: 200, api: :admin)
            assert_equal ["Unknown"], names

            post_origin({country: "multiple"})
            assert_api_response_conform(status: 200, api: :admin)
            assert_equal ["Multiple"], names
          end

          test "the junk placeholder rows are a 422 and nothing changes" do
            %w[Mulitple Mixed].each do |name|
              ::Books::Country.create!(name: name)

              post_origin({country: name})

              assert_api_response_conform(status: 422, api: :admin)
              assert_equal ["English", "French"], names
            end
          end

          test "a name not in the catalog is a 422 and nothing changes" do
            assert_no_difference -> { @book.book_countries.count } do
              assert_no_difference -> { SearchIndexRequest.count } do
                post_origin({country: "Englishh"})
              end
            end

            assert_api_response_conform(status: 422, api: :admin)
            assert_includes json[:detail], "Englishh"
            assert_match(/allowed/i, json[:detail])
            assert_equal %w[English French], names
          end

          test "a missing country, a non-string or an unknown field is a 400" do
            post_origin({})
            assert_api_response_conform(status: 400, api: :admin)
            post_origin({country: 5})
            assert_api_response_conform(status: 400, api: :admin)
            post_origin({country: "French", extra: 1})
            assert_api_response_conform(status: 400, api: :admin)
            assert_equal %w[English French], names
          end

          test "an unknown book is 404" do
            post_origin({country: "French"}, id: 999_999_999)
            assert_api_response_conform(status: 404, api: :admin)
          end

          test "a read-only token is 403" do
            post_origin({country: "French"}, token: ApiTokenSecrets::ADMIN_READ)
            assert_api_response_conform(status: 403, api: :admin)
          end

          test "an owner the policy may not let change the book is refused" do
            token = write_token
            ::Books::BookPolicy.any_instance.stubs(:update?).returns(false)

            post_origin({country: "Japanese"}, token: token)

            assert_api_response_conform(status: 403, api: :admin)
            assert_equal %w[English French], names
          end
        end
      end
    end
  end
end
