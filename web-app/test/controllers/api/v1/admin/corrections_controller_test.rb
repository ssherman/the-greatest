require "test_helper"

module Api
  module V1
    module Admin
      class CorrectionsControllerTest < ActionDispatch::IntegrationTest
        TOKEN = "lease-token-1".freeze
        NOTE = "Checked against two catalogues".freeze

        setup do
          host! "dev-new.thegreatestbooks.org"
          @correction = corrections(:war_and_peace_pending)
          @book = @correction.correctable
          lease(@correction)
        end

        teardown { Current.reset }

        def json = response.parsed_body

        def lease(correction, token: TOKEN, expires_at: 30.minutes.from_now)
          correction.update_columns(lease_token: token, lease_expires_at: expires_at, claimed_by_id: users(:admin_user).id)
        end

        def show(id = @correction.id, token: ApiTokenSecrets::ADMIN_READ)
          get "/api/v1/admin/corrections/#{id}", headers: bearer(token)
        end

        def claim(body = {}, token: ApiTokenSecrets::ADMIN)
          post "/api/v1/admin/corrections/claims", params: body, as: :json, headers: bearer(token)
        end

        def act(action, body = {}, id: @correction.id, token: ApiTokenSecrets::ADMIN)
          post "/api/v1/admin/corrections/#{id}/#{action}", params: body, as: :json, headers: bearer(token)
        end

        def file(body = nil, token: ApiTokenSecrets::ADMIN)
          body ||= filing
          post "/api/v1/admin/corrections", params: body, as: :json, headers: bearer(token)
        end

        def filing(**over)
          {book_id: books_books(:crime_and_punishment).id, notes: "The subtitle on this book is wrong.",
           sources: ["https://example.com/a"], queue: "book_facts"}.merge(over)
        end

        test "file creates an agent correction with 201 and sends no mail" do
          assert_no_difference -> { ActionMailer::Base.deliveries.size } do
            assert_difference -> { ::Correction.agent.count }, 1 do
              file
            end
          end

          assert_response :created
          assert_equal false, json["data"]["appended"]
          assert_equal "book_facts", ::Correction.find(json["data"]["id"]).source_queue
          assert_api_response_conform(status: 201, api: :admin)
        end

        test "file appends a second filing to the open row with 200" do
          file
          first_id = json["data"]["id"]
          assert_no_difference -> { ::Correction.count } do
            file(filing(notes: "A second finding about the same book."))
          end

          assert_response :ok
          assert_equal [first_id, true], [json["data"]["id"], json["data"]["appended"]]
          assert_api_response_conform(status: 200, api: :admin)
        end

        test "file answers 400 for malformed fields and an unknown queue" do
          [filing(book_id: "abc"), filing(book_id: 1.5), filing(sources: "https://example.com"), filing(sources: [1]),
            filing(notes: 5), filing(queue: "bogus"), filing(queue: 3)].each do |body|
            file(body)
            assert_response :bad_request, body.inspect
          end
          post "/api/v1/admin/corrections", params: "[1]", headers: bearer(ApiTokenSecrets::ADMIN).merge("CONTENT_TYPE" => "application/json")
          assert_response :bad_request
        end

        test "file answers 404 for an unknown book" do
          file(filing(book_id: 999_999_999))
          assert_response :not_found
        end

        test "file answers 409 while a correction on the book is under a live lease" do
          ::Correction.where(correctable: books_books(:crime_and_punishment)).destroy_all
          ::Correction.create!(correctable: books_books(:crime_and_punishment), notes: "reader", lease_token: "t", lease_expires_at: 10.minutes.from_now)
          file

          assert_response :conflict
        end

        test "file answers 422 for short notes, a bad source, NUL text and notes that overflow with the sources" do
          [filing(notes: "short"), filing(sources: ["javascript:alert(1)"]), filing(sources: []),
            filing(notes: "#{"a" * 30}\u0000"), filing(sources: ["https://example.com/\u0000"]),
            filing(notes: "n" * ::Correction::MAX_NOTES_LENGTH)].each do |body|
            file(body)
            assert_response :unprocessable_entity, body.inspect.truncate(80)
          end
        end

        test "file needs a token, and a read token is forbidden" do
          post "/api/v1/admin/corrections", params: filing, as: :json
          assert_response :unauthorized

          file(nil, token: ApiTokenSecrets::ADMIN_READ)
          assert_response :forbidden
        end

        test "claim leases pending books corrections and returns the lease" do
          ::Correction.update_all(lease_token: nil, lease_expires_at: nil)
          claim

          assert_response :success
          assert_not_empty json["data"]
          assert json["meta"]["lease_token"].present?
          assert_includes json["data"].map { it["id"] }, @correction.id
          assert_equal "Books::Book", json["data"].first["record"]["type"]
          assert_api_response_conform(status: 200, api: :admin)
        end

        test "claim rejects a bad limit with 400 and a read token with 403" do
          claim({limit: 99})
          assert_response :bad_request

          claim({}, token: ApiTokenSecrets::ADMIN_READ)
          assert_response :forbidden
        end

        test "show returns the fields with current values and never the submitter's address or identity" do
          show

          assert_response :success
          assert_api_response_conform(status: 200, api: :admin)
          field = json["data"]["fields"].find { it["name"] == "first_published_year" }
          assert_equal @book.first_published_year, field["current_value"]
          assert_equal 1867, field["proposed_value"]
          assert_equal true, json["data"]["submitted_by_reader"]
          assert_match %r{\A/admin/}, json["data"]["record"]["admin_path"]
          assert_match %r{\A/}, json["data"]["record"]["public_path"]
          assert_not_includes response.body, "submitter_ip"
          assert_not_includes response.body, "203.0.113.7"
          assert_not_includes response.body, users(:regular_user).email.to_s
          assert_not_includes response.body, TOKEN
        end

        test "show of a notes-only anonymous correction hides the submitter address" do
          other = corrections(:war_and_peace_notes_only)
          show(other.id)

          assert_response :success
          assert_equal false, json["data"]["submitted_by_reader"]
          assert_not_includes response.body, "203.0.113.7"
        end

        test "agent row reports source and queue and is never submitted by a reader" do
          @correction.update_columns(source: 1, source_queue: "origin")
          show

          assert_response :success
          assert_api_response_conform(status: 200, api: :admin)
          assert_equal "agent", json["data"]["source"]
          assert_equal "origin", json["data"]["source_queue"]
          assert_equal false, json["data"]["submitted_by_reader"]
        end

        test "reader row reports source reader" do
          show

          assert_equal "reader", json["data"]["source"]
          assert_nil json["data"]["source_queue"]
        end

        test "show of an unknown id is 404 and of a music correction is 404 on the books host" do
          show(0)
          assert_response :not_found

          show(corrections(:dark_side_pending).id)
          assert_response :not_found
        end

        test "resolve with the lease writes the field and answers 200" do
          act("resolve", {lease_token: TOKEN, accepted: {"first_published_year" => 1867}, note: NOTE})

          assert_response :success
          assert_equal "resolved", json["data"]["status"]
          assert_api_response_conform(status: 200, api: :admin)
          assert_equal 1867, @book.reload.first_published_year
        end

        test "reject and skip with the lease answer 200" do
          act("reject", {lease_token: TOKEN, note: NOTE})
          assert_response :success
          assert_equal "rejected", json["data"]["status"]

          other = corrections(:war_and_peace_notes_only)
          lease(other)
          act("skip", {lease_token: TOKEN, reason: "No tool can do this"}, id: other.id)
          assert_response :success
          assert_equal "needs_human", json["data"]["status"]
        end

        test "a wrong lease token is 409 on resolve, reject and skip" do
          act("resolve", {lease_token: "nope", accepted: {}, note: NOTE})
          assert_response :conflict
          act("reject", {lease_token: "nope", note: NOTE})
          assert_response :conflict
          act("skip", {lease_token: "nope", reason: NOTE})
          assert_response :conflict
        end

        test "a missing note is 422 and a non-string note is 400" do
          act("resolve", {lease_token: TOKEN, accepted: {}, note: ""})
          assert_response :unprocessable_content

          act("reject", {lease_token: TOKEN, note: 5})
          assert_response :bad_request
        end

        test "an accepted value that is not an object is 400" do
          act("resolve", {lease_token: TOKEN, accepted: [1867], note: NOTE})
          assert_response :bad_request

          act("resolve", {lease_token: TOKEN, accepted: "first_published_year", note: NOTE})
          assert_response :bad_request
        end

        test "an accepted key the reader did not propose is 422" do
          act("resolve", {lease_token: TOKEN, accepted: {"subtitle" => "x"}, note: NOTE})

          assert_response :unprocessable_content
        end

        test "an unknown id is 404 on every write" do
          %w[resolve reject skip].each do |action|
            act(action, {lease_token: TOKEN, note: NOTE, reason: NOTE}, id: 0)
            assert_response :not_found
          end
        end

        test "a correction deleted while leased is 404 on resolve, reject and skip" do
          book = ::Books::Book.create!(title: "Merged Away")
          gone = ::Correction.create!(correctable: book, notes: "Wrong title")
          lease(gone)
          ::Books::Book.where(id: book.id).delete_all

          show(gone.id)
          assert_response :success
          assert_nil json["data"]["record"]
          assert_equal [], json["data"]["fields"]

          %w[resolve reject skip].each do |action|
            act(action, {lease_token: TOKEN, note: NOTE, reason: NOTE, accepted: {}}, id: gone.id)
            assert_response :not_found, "#{action} answered #{response.status}"
          end
        end

        test "a user without books write access is 403 on every write" do
          # Minted by an admin (only admins may hold the scope), then handed to a reader whose role never changed.
          minted = Services::Api::Tokens.generate(user: users(:admin_user), name: "w", scopes: ["books:admin:write"],
            expires_at: 1.day.from_now).data
          minted[:token].update_columns(user_id: users(:books_viewer_user).id)
          secret = minted[:secret]

          claim({}, token: secret)
          assert_response :forbidden
          act("reject", {lease_token: TOKEN, note: NOTE}, token: secret)
          assert_response :forbidden
          assert_equal "pending", @correction.reload.status
        end
      end
    end
  end
end
