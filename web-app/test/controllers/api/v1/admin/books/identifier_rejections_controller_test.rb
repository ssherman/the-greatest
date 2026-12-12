require "test_helper"

module Api
  module V1
    module Admin
      module Books
        class IdentifierRejectionsControllerTest < ActionDispatch::IntegrationTest
          setup do
            host! "dev-new.thegreatestbooks.org"
            @book = books_books(:war_and_peace)
            @other_book = books_books(:crime_and_punishment)
            @admin = users(:admin_user)
          end

          def json = response.parsed_body.deep_symbolize_keys

          def reject_value(book, value, note: "wrong book")
            row = Identifier.create!(identifiable: book, identifier_type: :books_work_isbn13, value: value, source: :amazon)
            Sidekiq::Testing.fake! do
              Services::Books::IdentifierRejections::Reject.call(book: book, identifier: row, note: note, user: @admin).data[:rejection]
            end
          end

          def list(book = @book, token: ApiTokenSecrets::ADMIN_READ)
            get "/api/v1/admin/books/#{book.id}/identifier_rejections", headers: bearer(token)
          end

          def restore(book, rejection_id, token: ApiTokenSecrets::ADMIN)
            delete "/api/v1/admin/books/#{book.id}/identifier_rejections/#{rejection_id}", headers: bearer(token)
          end

          test "list returns the book's rejections, newest first" do
            older = reject_value(@book, "9780544273443")
            newer = reject_value(@book, "9780140449136")
            reject_value(@other_book, "9780140449129")

            list
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal [newer.id, older.id], json[:data].map { |row| row[:id] }
            assert_equal "isbn", json[:data].first[:family]
            assert_equal 1, json[:data].first[:removed_rows].size
          end

          test "list of a book with none is an empty page" do
            list
            assert_api_response_conform(status: 200, api: :admin)
            assert_empty json[:data]
          end

          test "list needs the read scope and a real book" do
            list(token: ApiTokenSecrets::MEMBER)
            assert_response :forbidden
            get "/api/v1/admin/books/999999999/identifier_rejections", headers: bearer(ApiTokenSecrets::ADMIN_READ)
            assert_response :not_found
          end

          test "restore returns restored and skipped rows" do
            rejection = reject_value(@book, "9780544273443")

            restore(@book, rejection.id)
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal rejection.id, json[:data][:id]
            assert_equal ["books_work_isbn13"], json[:restored].map { |row| row[:identifier_type] }
            assert_empty json[:skipped]
            assert_not ::Books::IdentifierRejection.exists?(rejection.id)
            assert Identifier.exists?(identifiable: @book, identifier_type: :books_work_isbn13, value: "9780544273443")
          end

          test "restore reports a row it had to skip" do
            rejection = reject_value(@book, "9780544273443")
            rejection.update!(removed_rows: rejection.removed_rows + [rejection.removed_rows.first.merge("holder_type" => "Books::Edition", "holder_id" => 0)])

            restore(@book, rejection.id)
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal 1, json[:restored].size
            assert_equal "holder no longer exists", json[:skipped].first[:reason]
            assert_equal 0, json[:skipped].first[:row][:holder_id]
          end

          test "restoring another book's rejection is a 404" do
            rejection = reject_value(@other_book, "9780544273443")

            restore(@book, rejection.id)
            assert_api_response_conform(status: 404, api: :admin)

            assert ::Books::IdentifierRejection.exists?(rejection.id)
          end

          test "restore needs the write scope" do
            rejection = reject_value(@book, "9780544273443")

            restore(@book, rejection.id, token: ApiTokenSecrets::ADMIN_READ)
            assert_response :forbidden
            assert ::Books::IdentifierRejection.exists?(rejection.id)
          end
        end
      end
    end
  end
end
