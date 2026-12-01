require "test_helper"

module Api
  module V1
    module Books
      module My
        class RankingConfigurationListsControllerTest < ActionDispatch::IntegrationTest
          setup do
            host! "dev-new.thegreatestbooks.org"
            @user = users(:regular_user)
            @headers = bearer(ApiTokenSecrets::RANKINGS)
            Rails.application.config.x.rate_limit_store.clear
            ::RankingConfigurations::RefreshJob.stubs(:perform_async)

            @user.ranking_configurations.destroy_all
            @mine = ::Books::RankingConfiguration.create!(name: "Mine", global: false, user: @user, needs_refresh: false)
            @on = ::Books::List.create!(name: "Already here", source: "Test", status: :active)
            ::RankedList.create!(list: @on, ranking_configuration: @mine, weight: 5)
            @off_a = ::Books::List.create!(name: "Zebra critics", source: "Test", status: :active)
            @off_b = ::Books::List.create!(name: "Apple readers", source: "Test", status: :active)
            @draft = ::Books::List.create!(name: "Draft", source: "Test", status: :unapproved)
          end

          def json = response.parsed_body.deep_symbolize_keys

          def path(suffix) = "/api/v1/my/ranking_configurations/#{@mine.id}/#{suffix}"

          def refresh_store = Rails.application.config.x.rate_limit_store

          def spend_refreshes(count)
            count.times { refresh_store.increment(::RankingConfigurations::RefreshCap.cache_key(@user), 1, expires_in: ::RankingConfigurations::RefreshCap::WINDOW) }
          end

          def run_state(status)
            @mine.update_columns(refresh_status: ::RankingConfiguration.refresh_statuses[status], refresh_requested_at: Time.current)
          end

          def service_token
            service = users(:agent_runner_service_account)
            token = "tg_#{"q" * 40}"
            ApiToken.create!(user: service, name: "svc", token_digest: Digest::SHA256.hexdigest(token), token_prefix: token[0, 12], scopes: ["books:read", "books:rankings:write"])
            [service, token]
          end

          test "add puts lists on the ranking, marks it stale and returns the full resource" do
            post path("lists"), params: {list_ids: [@off_a.id, @off_b.id]}, as: :json, headers: @headers
            assert_api_conform(status: 200)

            assert_equal 2, json[:meta][:added]
            assert json[:data][:needs_refresh]
            assert_equal 3, json[:data][:list_count]
            assert json[:data].key?(:refreshes_remaining)
            assert_equal [@on.id, @off_a.id, @off_b.id].sort, @mine.ranked_lists.pluck(:list_id).sort
          end

          test "add counts only what was new" do
            post path("lists"), params: {list_ids: [@on.id, @off_a.id]}, as: :json, headers: @headers
            assert_equal 1, json[:meta][:added]
          end

          test "add refuses a body that is not a list of ids, an empty one and one over the batch limit" do
            post path("lists"), params: {list_ids: "1,2"}, as: :json, headers: @headers
            assert_api_response_conform(status: 400)
            post path("lists"), params: {list_ids: []}, as: :json, headers: @headers
            assert_api_response_conform(status: 400)
            post path("lists"), params: {}, as: :json, headers: @headers
            assert_api_response_conform(status: 400)
            post path("lists"), params: {list_ids: (1..1001).to_a}, as: :json, headers: @headers
            assert_api_response_conform(status: 400)
            post path("lists"), params: {list_ids: [@off_a.id], extra: 1}, as: :json, headers: @headers
            assert_api_response_conform(status: 422)
            assert_equal 1, @mine.ranked_lists.count
          end

          test "add names an inactive list and adds nothing" do
            post path("lists"), params: {list_ids: [@off_a.id, @draft.id]}, as: :json, headers: @headers
            assert_api_conform(status: 404)

            assert_includes json[:detail], @draft.id.to_s
            assert_equal 1, @mine.ranked_lists.count
          end

          test "remove takes a JSON body or a comma-separated query and reports how many went" do
            [@off_a, @off_b].each { |list| ::RankedList.create!(list: list, ranking_configuration: @mine, weight: 1) }

            delete path("lists"), params: {list_ids: [@on.id, @off_a.id, @off_b.id]}, as: :json, headers: @headers
            assert_response :success
            assert_equal 3, json[:meta][:removed]
            assert_equal 0, json[:data][:list_count]
            assert json[:data][:needs_refresh]

            [@off_a, @off_b].each { |list| ::RankedList.create!(list: list, ranking_configuration: @mine, weight: 1) }
            delete path("lists") + "?list_ids=#{@off_a.id},#{@off_b.id}", headers: @headers
            assert_api_conform(status: 200)
            assert_equal 2, json[:meta][:removed]
          end

          test "remove refuses a bad query, an unknown list and nothing named" do
            delete path("lists") + "?list_ids=abc", headers: @headers
            assert_api_conform(status: 400)
            delete path("lists"), headers: @headers
            assert_api_response_conform(status: 400)
            delete path("lists") + "?list_ids=#{@draft.id}", headers: @headers
            assert_api_conform(status: 404)
            assert_equal 1, @mine.ranked_lists.count
          end

          test "another member's ranking is a 404 on every one of the four" do
            theirs = ::Books::RankingConfiguration.create!(name: "Theirs", global: false, user: users(:admin_user))

            post "/api/v1/my/ranking_configurations/#{theirs.id}/lists", params: {list_ids: [@off_a.id]}, as: :json, headers: @headers
            assert_api_conform(status: 404)
            delete "/api/v1/my/ranking_configurations/#{theirs.id}/lists?list_ids=#{@off_a.id}", headers: @headers
            assert_api_conform(status: 404)
            get "/api/v1/my/ranking_configurations/#{theirs.id}/available_lists", headers: @headers
            assert_api_conform(status: 404)
            post "/api/v1/my/ranking_configurations/#{theirs.id}/refresh", headers: @headers
            assert_api_conform(status: 404)
          end

          test "a non-member is told it is members only, for all four" do
            service, token = service_token
            theirs = ::Books::RankingConfiguration.create!(name: "Svc", global: false, user: service)
            base = "/api/v1/my/ranking_configurations/#{theirs.id}"

            post "#{base}/lists", params: {list_ids: [@off_a.id]}, as: :json, headers: bearer(token)
            assert_api_conform(status: 403)
            assert_equal "membership_required", json[:code]
            delete "#{base}/lists?list_ids=#{@off_a.id}", headers: bearer(token)
            assert_api_conform(status: 403)
            get "#{base}/available_lists", headers: bearer(token)
            assert_api_conform(status: 403)
            post "#{base}/refresh", headers: bearer(token)
            assert_api_conform(status: 403)
            assert_equal "membership_required", json[:code]
            assert_equal 0, ::RankedList.where(ranking_configuration_id: theirs.id).count
            assert_equal 20, ::RankingConfigurations::RefreshCap.remaining(service)
          end

          test "a token without the write scope cannot add, remove or refresh" do
            read = bearer(ApiTokenSecrets::LIBRARY_READ)
            post path("lists"), params: {list_ids: [@off_a.id]}, as: :json, headers: read
            assert_api_conform(status: 403)
            delete path("lists") + "?list_ids=#{@on.id}", headers: read
            assert_api_conform(status: 403)
            post path("refresh"), headers: read
            assert_api_conform(status: 403)
          end

          test "available lists are the active lists not on the ranking, by name, with penalty tags and no weight" do
            ::ListPenalty.find_or_create_by!(list: @off_b, penalty: penalties(:global_penalty))

            get path("available_lists"), headers: @headers
            assert_api_conform(status: 200)

            ids = json[:data].map { |row| row[:id] }
            assert_includes ids, @off_a.id
            assert_not_includes ids, @on.id
            assert_not_includes ids, @draft.id
            assert_operator ids.index(@off_b.id), :<, ids.index(@off_a.id)
            row = json[:data].find { |r| r[:id] == @off_b.id }
            assert_nil row[:weight]
            assert_equal [penalties(:global_penalty).id], row[:penalty_tags].map { |t| t[:id] }
            assert_equal 0, row[:item_count]
          end

          test "available lists narrow by q and page" do
            get path("available_lists") + "?q=zebra", headers: @headers
            assert_api_conform(status: 200)
            assert_equal [@off_a.id], json[:data].map { |row| row[:id] }

            get path("available_lists") + "?per_page=1&page=1", headers: @headers
            assert_api_conform(status: 200)
            assert_equal 1, json[:data].size
            assert_operator json[:meta][:total_count], :>=, 2

            get path("available_lists") + "?q=%20%20", headers: @headers
            assert_api_conform(status: 400)
          end

          test "refresh answers 202 with the full resource and spends one" do
            ::Services::RankingConfigurations::RequestRefresh.expects(:call).with(config: @mine).once.returns(
              ::Services::RankingConfigurations::RequestRefresh::Result.new(success?: true, data: {ranking_configuration: @mine, reason: nil}, errors: [])
            )

            post path("refresh"), headers: @headers
            assert_api_conform(status: 202)

            assert_equal 19, json[:data][:refreshes_remaining]
            assert_equal 19, ::RankingConfigurations::RefreshCap.remaining(@user)
          end

          test "refresh really claims the run" do
            post path("refresh"), headers: @headers
            assert_api_conform(status: 202)
            assert_equal "queued", json[:data][:refresh_status]
          end

          test "a refresh that could not be queued is a 503 and the run is released" do
            ::RankingConfigurations::RefreshJob.stubs(:perform_async).raises(Redis::CannotConnectError)

            post path("refresh"), headers: @headers
            assert_api_conform(status: 503)

            assert_equal "failed", @mine.reload.refresh_status
          end

          test "refresh during a run is a 409 and does not count" do
            run_state(:running)
            spend_refreshes(3)

            post path("refresh"), headers: @headers
            assert_api_conform(status: 409)

            assert_equal 17, ::RankingConfigurations::RefreshCap.remaining(@user)
          end

          test "a refresh refused by the policy does not count" do
            service, token = service_token
            theirs = ::Books::RankingConfiguration.create!(name: "Svc", global: false, user: service)

            post "/api/v1/my/ranking_configurations/#{theirs.id}/refresh", headers: bearer(token)
            assert_api_conform(status: 403)
            assert_equal 20, ::RankingConfigurations::RefreshCap.remaining(service)
          end

          test "the 21st refresh in a day is a 429 with Retry-After, and a 409 still comes first" do
            spend_refreshes(20)

            post path("refresh"), headers: @headers
            assert_api_conform(status: 429)
            assert_equal "rate_limited", json[:code]
            assert_includes json[:detail], "20"
            assert response.headers["Retry-After"].to_i.positive?

            run_state(:running)
            post path("refresh"), headers: @headers
            assert_api_conform(status: 409)
          end

          test "twenty spent on the web means the API refuses the next" do
            freeze_time do
              sign_in_as @user, stub_auth: true
              ::RankingConfigurations::RefreshCap::LIMIT.times do
                post "/my/rankings/#{@mine.id}/refresh"
                @mine.update_columns(refresh_status: ::RankingConfiguration.refresh_statuses[:idle])
              end
              assert_equal 0, ::RankingConfigurations::RefreshCap.remaining(@user)

              post path("refresh"), headers: @headers
              assert_api_conform(status: 429)
              assert_equal "idle", @mine.reload.refresh_status
            end
          end

          test "twenty spent over the API means the web refuses the next" do
            freeze_time do
              ::RankingConfigurations::RefreshCap::LIMIT.times do
                post path("refresh"), headers: @headers
                assert_api_conform(status: 202)
                @mine.update_columns(refresh_status: ::RankingConfiguration.refresh_statuses[:idle])
              end
              assert_equal 0, ::RankingConfigurations::RefreshCap.remaining(@user)

              sign_in_as @user, stub_auth: true
              post "/my/rankings/#{@mine.id}/refresh"
              assert_match(/used all 20 refreshes/, flash[:alert])
              assert_equal "idle", @mine.reload.refresh_status
            end
          end
        end
      end
    end
  end
end
