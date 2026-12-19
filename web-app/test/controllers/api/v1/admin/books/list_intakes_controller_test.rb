require "test_helper"

module Api
  module V1
    module Admin
      module Books
        # POST /api/v1/admin/list_intakes/claims and /:id/{reject,skip,renew}.
        class ListIntakesControllerTest < ActionDispatch::IntegrationTest
          WRITE = ApiTokenSecrets::ADMIN
          READ = ApiTokenSecrets::ADMIN_READ

          setup do
            host! "dev-new.thegreatestbooks.org"
            ::Books::List.unapproved.update_all(status: ::Books::List.statuses[:rejected])
            @list = ::Books::List.create!(name: "Intake Queue One", status: :unapproved)
            @other = ::Books::List.create!(name: "Intake Queue Two", status: :unapproved)
          end

          def json = response.parsed_body.deep_symbolize_keys

          def send_raw(url, body = nil, token: WRITE)
            post url, params: body.is_a?(String) ? body : body&.to_json, headers: bearer(token).merge("CONTENT_TYPE" => "application/json")
          end

          def claim(body = {}, token: WRITE) = send_raw("/api/v1/admin/list_intakes/claims", body, token: token)

          def act(list_id, action, body, token: WRITE) = send_raw("/api/v1/admin/list_intakes/#{list_id}/#{action}", body, token: token)

          def claimed_token
            claim
            assert_response :success
            json[:meta][:lease_token]
          end

          test "claim returns one list with its open audit and the lease" do
            claim
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal 1, json[:data].size
            assert_equal @list.id, json[:data].first[:id]
            assert_not_nil json[:data].first[:open_audit]
            assert json[:meta][:lease_token].present?
            assert_equal 1, json[:meta][:remaining]
          end

          test "claim with no body works" do
            send_raw("/api/v1/admin/list_intakes/claims", nil)
            assert_response :success
            assert_equal 1, json[:data].size
          end

          test "claim of a limit outside 1 to 3 is 400" do
            claim({limit: 4})
            assert_api_response_conform(status: 400, api: :admin)
            claim({limit: 0})
            assert_response :bad_request
          end

          test "claim with null limit and list_id uses the defaults" do
            claim({limit: nil, list_id: nil})
            assert_response :success
            assert_equal 1, json[:data].size
          end

          test "claim with a non-integer limit or list_id is 400" do
            claim({limit: "2"})
            assert_response :bad_request
            claim({list_id: "x"})
            assert_response :bad_request
          end

          test "claim of an unknown list_id is 404" do
            claim({list_id: 0})
            assert_api_response_conform(status: 404, api: :admin)
          end

          test "a one-list claim reports the queue's remaining, not the one list" do
            claim({list_id: @other.id})
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal [@other.id], json[:data].map { |l| l[:id] }
            assert_equal 1, json[:meta][:remaining]
          end

          test "a one-list claim on a held list is 409" do
            claim
            claim({list_id: @list.id}, token: other_admin_token)
            assert_api_response_conform(status: 409, api: :admin)
          end

          test "a read-only token is 403 on every action" do
            claim({}, token: READ)
            assert_response :forbidden
            act(@list.id, "reject", {lease_token: "x", reason: "r"}, token: READ)
            assert_response :forbidden
          end

          test "reject closes the list and returns it" do
            token = claimed_token
            act(@list.id, "reject", {lease_token: token, reason: "Not a books list."})
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal @list.id, json[:data][:id]
            assert @list.reload.rejected?
          end

          test "reject with a duplicate_of_list_id" do
            token = claimed_token
            act(@list.id, "reject", {lease_token: token, reason: "Duplicate.", duplicate_of_list_id: @other.id})
            assert_response :success
            assert @list.reload.rejected?
            note = ListAudit.where(list_id: @list.id).order(:id).last.note
            assert_includes note, "Duplicate."
            assert_includes note, "duplicate of list #{@other.id}"
          end

          test "reject with a non-integer duplicate_of_list_id is 400" do
            token = claimed_token
            act(@list.id, "reject", {lease_token: token, reason: "Duplicate.", duplicate_of_list_id: @other.id.to_s})
            assert_response :bad_request
            assert @list.reload.unapproved?
          end

          test "skip hands the list to a person" do
            token = claimed_token
            act(@list.id, "skip", {lease_token: token, reason: "Cannot settle it."})
            assert_api_response_conform(status: 200, api: :admin)

            assert_not_nil @list.reload.needs_human_at
          end

          test "renew pushes the lease out" do
            token = claimed_token
            act(@list.id, "renew", {lease_token: token})
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal @list.id, json[:data][:list_id]
            assert json[:data][:lease_expires_at].present?
          end

          test "reject, skip and renew with a wrong token are 409" do
            claimed_token
            act(@list.id, "reject", {lease_token: "wrong", reason: "r"})
            assert_api_response_conform(status: 409, api: :admin)
            act(@list.id, "skip", {lease_token: "wrong", reason: "r"})
            assert_response :conflict
            act(@list.id, "renew", {lease_token: "wrong"})
            assert_response :conflict
            assert @list.reload.unapproved?
          end

          test "reject and skip with a blank reason are 422" do
            token = claimed_token
            act(@list.id, "reject", {lease_token: token, reason: " "})
            assert_api_response_conform(status: 422, api: :admin)
            act(@list.id, "skip", {lease_token: token, reason: ""})
            assert_response :unprocessable_content
          end

          test "a non-string lease_token is 400" do
            claimed_token
            %w[reject skip].each do |action|
              act(@list.id, action, {lease_token: 5, reason: "r"})
              assert_response :bad_request
            end
            act(@list.id, "renew", {lease_token: 5})
            assert_response :bad_request
          end

          test "an unknown body key is 422" do
            token = claimed_token
            act(@list.id, "renew", {lease_token: token, extra: 1})
            assert_response :unprocessable_content
            claim({bogus: 1})
            assert_response :unprocessable_content
          end

          test "an unknown list is 404" do
            act(0, "renew", {lease_token: "x"})
            assert_response :not_found
          end

          test "a token whose owner fails the list policy is 403" do
            token = claimed_token
            ::Books::ListPolicy.any_instance.stubs(:update?).returns(false)
            claim
            assert_response :forbidden
            act(@list.id, "renew", {lease_token: token})
            assert_response :forbidden
          end

          test "finish with the lease token and a covered_year activates the list on that year's ranking" do
            token = claimed_token
            audit = ListAudit.in_progress.find_by!(list_id: @list.id)
            year = ranking_configurations(:books_year_2025)
            @list.update!(covered_year: 2025)
            ::Services::RankingConfigurations::RequestRefresh.stubs(:call)
            post "/api/v1/admin/list_audits/#{audit.id}/finish",
              params: {verdict: "verified", note: "Matches.", sources: ["https://example.com/list"], lease_token: token, rows_match_source: true}.to_json,
              headers: bearer(WRITE).merge("CONTENT_TYPE" => "application/json")
            assert_response :success
            assert_equal true, json[:activated]
            assert @list.reload.active?
            assert RankedList.exists?(list: @list, ranking_configuration: year)
          end

          test "finish with a non-integer ranking_configuration_id or non-string lease_token is 400" do
            claimed_token
            audit = ListAudit.in_progress.find_by!(list_id: @list.id)
            ["ranking_configuration_id", "lease_token"].zip(["1", 5]).each do |key, value|
              post "/api/v1/admin/list_audits/#{audit.id}/finish",
                params: {:verdict => "unverifiable", :note => "n", :sources => [], key => value}.to_json,
                headers: bearer(WRITE).merge("CONTENT_TYPE" => "application/json")
              assert_response :bad_request
            end
          end

          test "release of an intake audit with the lease token is accepted and a non-string token is 400" do
            token = claimed_token
            audit = ListAudit.in_progress.find_by!(list_id: @list.id)
            post "/api/v1/admin/list_audits/#{audit.id}/release", params: {lease_token: 5}.to_json,
              headers: bearer(WRITE).merge("CONTENT_TYPE" => "application/json")
            assert_response :bad_request
            post "/api/v1/admin/list_audits/#{audit.id}/release", params: {lease_token: token, note: "back"}.to_json,
              headers: bearer(WRITE).merge("CONTENT_TYPE" => "application/json")
            assert_response :success
            assert_nil @list.reload.lease_token
          end

          test "finish and release of a claimed list without a lease_token are 409" do
            claimed_token
            audit = ListAudit.in_progress.find_by!(list_id: @list.id)
            post "/api/v1/admin/list_audits/#{audit.id}/finish",
              params: {verdict: "unverifiable", note: "n", sources: []}.to_json,
              headers: bearer(WRITE).merge("CONTENT_TYPE" => "application/json")
            assert_response :conflict
            post "/api/v1/admin/list_audits/#{audit.id}/release", params: {}.to_json,
              headers: bearer(WRITE).merge("CONTENT_TYPE" => "application/json")
            assert_response :conflict
            assert audit.reload.in_progress?
          end

          def other_admin_token
            user = User.create!(email: "intake-admin@example.com", display_name: "Second Admin", role: :admin, email_verified: true,
              original_signup_domain: "thegreatestbooks.org")
            secret = "tg_#{"y" * 40}"
            ApiToken.create!(user: user, name: "second", token_digest: Digest::SHA256.hexdigest(secret), token_prefix: secret[0, 12],
              scopes: ["books:admin:write"], expires_at: 30.days.from_now)
            secret
          end
        end
      end
    end
  end
end
