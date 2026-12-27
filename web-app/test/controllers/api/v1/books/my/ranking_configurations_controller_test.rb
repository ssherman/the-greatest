require "test_helper"

module Api
  module V1
    module Books
      module My
        class RankingConfigurationsControllerTest < ActionDispatch::IntegrationTest
          setup do
            host! "dev-new.thegreatestbooks.org"
            @user = users(:regular_user)
            @headers = bearer(ApiTokenSecrets::RANKINGS)
            @entry = ::RankingConfigurations::Registry.find(:books, "books")
            @official = ranking_configurations(:books_global)
            ::RankingConfigurations::RefreshJob.stubs(:perform_async)

            @list_a = ::Books::List.create!(name: "Critics", source: "Test", status: :active)
            @list_b = ::Books::List.create!(name: "Readers", source: "Test", status: :active)
            [@list_a, @list_b].each { |list| ::RankedList.create!(list: list, ranking_configuration: @official, weight: 10) }

            @review_focus = penalties(:books_penalty)
            @coverage = penalties(:global_penalty)
            ::ListPenalty.find_or_create_by!(list: @list_a, penalty: @coverage)
            @official.penalty_applications.destroy_all
            @official.penalty_applications.create!(penalty: @review_focus, value: 20)
            @official.penalty_applications.create!(penalty: @coverage, value: 40)

            # The fixtures give this user two rankings already; start from none.
            @user.ranking_configurations.destroy_all
          end

          def json = response.parsed_body.deep_symbolize_keys

          def make_ranking(name: "Mine", user: @user)
            ::Books::RankingConfiguration.create!(name: name, global: false, user: user, needs_refresh: false)
          end

          def penalty_state(config)
            config.penalty_applications.pluck(:penalty_id, :value).to_h
          end

          test "index lists only the caller's books rankings" do
            mine = make_ranking
            make_ranking(name: "Theirs", user: users(:admin_user))

            get "/api/v1/my/ranking_configurations", headers: @headers
            assert_api_conform(status: 200)

            assert_equal [mine.id], json[:data].map { |row| row[:id] }
            assert_equal "books", json[:data].first[:kind]
            assert_not json[:data].first.key?(:penalties)
          end

          test "show carries every penalty and the refreshes remaining" do
            mine = make_ranking
            mine.penalty_applications.create!(penalty: @review_focus, value: 7)

            get "/api/v1/my/ranking_configurations/#{mine.id}", headers: @headers
            assert_api_conform(status: 200)

            assert_equal 20, json[:data][:refreshes_remaining]
            by_id = json[:data][:penalties].index_by { |p| p[:id] }
            assert_equal [true, 7], [by_id[@review_focus.id][:enabled], by_id[@review_focus.id][:value]]
            assert_equal [false, nil], [by_id[@coverage.id][:enabled], by_id[@coverage.id][:value]]
            assert_equal ::RankingConfigurations::Registry.penalties_for(@entry).pluck(:id).sort, by_id.keys.sort
            assert_equal "https://dev-new.thegreatestbooks.org/rc/#{mine.id}", json[:data][:url]
          end

          test "another user's ranking is a 404 on show, update and delete" do
            theirs = make_ranking(user: users(:admin_user))

            get "/api/v1/my/ranking_configurations/#{theirs.id}", headers: @headers
            assert_api_conform(status: 404)
            patch "/api/v1/my/ranking_configurations/#{theirs.id}", params: {name: "x"}, as: :json, headers: @headers
            assert_api_conform(status: 404)
            delete "/api/v1/my/ranking_configurations/#{theirs.id}", headers: @headers
            assert_api_conform(status: 404)
            assert ::RankingConfiguration.exists?(theirs.id)
          end

          test "create from the official ranking without a list keeps the rest, the official penalties, and spends no refresh" do
            post "/api/v1/my/ranking_configurations", params: {name: "Only critics", exclude_list_ids: [@list_b.id]}, as: :json, headers: @headers
            assert_api_conform(status: 201)

            created = ::RankingConfiguration.find(json[:data][:id])
            assert_equal @user, created.user
            assert_includes created.ranked_lists.pluck(:list_id), @list_a.id
            assert_not_includes created.ranked_lists.pluck(:list_id), @list_b.id
            assert_equal({@review_focus.id => 20, @coverage.id => 40}, penalty_state(created))
            assert_equal "queued", json[:data][:refresh_status]
            assert_equal 20, ::RankingConfigurations::RefreshCap.remaining(@user)
            assert_equal 20, json[:data][:refreshes_remaining]
          end

          test "create with one penalty change leaves every other penalty at the official value" do
            post "/api/v1/my/ranking_configurations", params: {name: "Tweaked", penalties: {@review_focus.id.to_s => {value: 4}}}, as: :json, headers: @headers
            assert_api_conform(status: 201)

            created = ::RankingConfiguration.find(json[:data][:id])
            assert_equal({@review_focus.id => 4, @coverage.id => 40}, penalty_state(created))
          end

          test "create can turn an official penalty off" do
            post "/api/v1/my/ranking_configurations", params: {name: "Lenient", penalties: {@coverage.id.to_s => {enabled: false}}}, as: :json, headers: @headers
            assert_api_conform(status: 201)

            assert_equal({@review_focus.id => 20}, penalty_state(::RankingConfiguration.find(json[:data][:id])))
          end

          test "create from scratch starts with no penalties and only the chosen lists, with settings and sharing" do
            post "/api/v1/my/ranking_configurations", params: {
              name: "Blank", start: "scratch", list_ids: [@list_a.id], shared: true,
              settings: {exponent: 2.0}, penalties: {@review_focus.id.to_s => {enabled: true, value: 9}}
            }, as: :json, headers: @headers
            assert_api_conform(status: 201)

            created = ::RankingConfiguration.find(json[:data][:id])
            assert_equal [@list_a.id], created.ranked_lists.pluck(:list_id)
            assert_equal({@review_focus.id => 9}, penalty_state(created))
            assert created.user_shared
            assert_equal true, json[:data][:shared]
            assert_equal 2.0, created.exponent.to_f
          end

          test "scratch with exclude_list_ids and official with list_ids are 400" do
            post "/api/v1/my/ranking_configurations", params: {name: "A", start: "scratch", exclude_list_ids: [@list_a.id]}, as: :json, headers: @headers
            assert_api_response_conform(status: 400)
            post "/api/v1/my/ranking_configurations", params: {name: "B", list_ids: [@list_a.id]}, as: :json, headers: @headers
            assert_api_response_conform(status: 400)
            assert_equal 0, @user.ranking_configurations.count
          end

          test "an unknown penalty id is a 422 naming it and creates nothing" do
            post "/api/v1/my/ranking_configurations", params: {name: "Bad", penalties: {"999991" => {value: 5}, "999992" => {value: 5}}}, as: :json, headers: @headers
            assert_api_response_conform(status: 422)

            assert_match(/999991/, json[:detail])
            assert_match(/999992/, json[:detail])
            assert_equal 0, @user.ranking_configurations.count
          end

          test "enabling a penalty that is off without a value is a 422 naming it" do
            post "/api/v1/my/ranking_configurations", params: {name: "Bad", start: "scratch", penalties: {@review_focus.id.to_s => {enabled: true}}}, as: :json, headers: @headers
            assert_api_response_conform(status: 422)

            assert_match(/#{@review_focus.id}/, json[:detail])
            assert_equal 0, @user.ranking_configurations.count
          end

          test "malformed penalty changes are 400" do
            [
              {@review_focus.id.to_s => {}},
              {@review_focus.id.to_s => {value: 101}},
              {@review_focus.id.to_s => {value: "5"}},
              {@review_focus.id.to_s => {enabled: "yes"}},
              {"abc" => {value: 5}},
              [1, 2]
            ].each do |penalties|
              post "/api/v1/my/ranking_configurations", params: {name: "Bad", penalties: penalties}, as: :json, headers: @headers
              assert_api_response_conform(status: 400)
            end
            assert_equal 0, @user.ranking_configurations.count
          end

          test "an unknown list id is a 404 naming it and creates nothing" do
            post "/api/v1/my/ranking_configurations", params: {name: "Bad", exclude_list_ids: [@list_a.id, 999_991]}, as: :json, headers: @headers
            assert_api_response_conform(status: 404)

            assert_match(/999991/, json[:detail])
            assert_equal 0, @user.ranking_configurations.count
          end

          test "more list ids than the batch maximum is a 400" do
            Rails.application.config.x.api.stubs(:ranking_lists_batch_max).returns(1)
            post "/api/v1/my/ranking_configurations", params: {name: "Big", exclude_list_ids: [@list_a.id, @list_b.id]}, as: :json, headers: @headers
            assert_api_response_conform(status: 400)
          end

          test "an unknown setting or body key is a 422 naming it" do
            post "/api/v1/my/ranking_configurations", params: {name: "Bad", settings: {bogus: 1}}, as: :json, headers: @headers
            assert_api_response_conform(status: 422)
            assert_match(/bogus/, json[:detail])

            post "/api/v1/my/ranking_configurations", params: {name: "Bad", colour: "red"}, as: :json, headers: @headers
            assert_api_response_conform(status: 422)
            assert_match(/colour/, json[:detail])
          end

          test "a setting that fails the model's rules is a 422" do
            post "/api/v1/my/ranking_configurations", params: {name: "Bad", settings: {exponent: 99}}, as: :json, headers: @headers
            assert_api_response_conform(status: 422)
            assert_equal 0, @user.ranking_configurations.count
          end

          test "a missing name, a wrong type and a null byte are 400" do
            post "/api/v1/my/ranking_configurations", params: {}, as: :json, headers: @headers
            assert_api_response_conform(status: 400)
            post "/api/v1/my/ranking_configurations", params: {name: "A", shared: "yes"}, as: :json, headers: @headers
            assert_api_response_conform(status: 400)
            post "/api/v1/my/ranking_configurations", params: {name: "A\u0000"}, as: :json, headers: @headers
            assert_api_response_conform(status: 400)
          end

          test "the sixth ranking is a 422" do
            5.times { |i| make_ranking(name: "R#{i}") }

            post "/api/v1/my/ranking_configurations", params: {name: "Sixth"}, as: :json, headers: @headers
            assert_api_response_conform(status: 422)
            assert_equal 5, @user.ranking_configurations.count
          end

          test "update changes only the named penalty and marks the ranking stale" do
            mine = make_ranking
            mine.penalty_applications.create!(penalty: @review_focus, value: 20)
            mine.penalty_applications.create!(penalty: @coverage, value: 40)

            patch "/api/v1/my/ranking_configurations/#{mine.id}", params: {penalties: {@coverage.id.to_s => {enabled: false}}}, as: :json, headers: @headers
            assert_api_conform(status: 200)

            assert_equal({@review_focus.id => 20}, penalty_state(mine.reload))
            assert mine.needs_refresh?
            assert_equal true, json[:data][:needs_refresh]
          end

          test "update of name and sharing alone keeps penalties and does not mark it stale" do
            mine = make_ranking
            mine.penalty_applications.create!(penalty: @review_focus, value: 20)

            patch "/api/v1/my/ranking_configurations/#{mine.id}", params: {name: "Renamed", shared: true}, as: :json, headers: @headers
            assert_api_conform(status: 200)

            mine.reload
            assert_equal "Renamed", mine.name
            assert mine.user_shared
            assert_equal({@review_focus.id => 20}, penalty_state(mine))
            assert_not mine.needs_refresh?
          end

          test "update with settings sets them" do
            mine = make_ranking
            patch "/api/v1/my/ranking_configurations/#{mine.id}", params: {settings: {exponent: 4.0}}, as: :json, headers: @headers
            assert_api_conform(status: 200)

            assert_equal 4.0, mine.reload.exponent.to_f
            assert mine.needs_refresh?
          end

          test "update with an empty body is a 400 and with an unknown key a 422" do
            mine = make_ranking
            patch "/api/v1/my/ranking_configurations/#{mine.id}", params: {}, as: :json, headers: @headers
            assert_api_response_conform(status: 400)
            patch "/api/v1/my/ranking_configurations/#{mine.id}", params: {start: "scratch"}, as: :json, headers: @headers
            assert_api_response_conform(status: 422)
          end

          test "a refused penalty change on update writes nothing" do
            mine = make_ranking
            mine.penalty_applications.create!(penalty: @review_focus, value: 20)

            patch "/api/v1/my/ranking_configurations/#{mine.id}", params: {name: "Changed", penalties: {"999991" => {value: 5}}}, as: :json, headers: @headers
            assert_api_response_conform(status: 422)

            assert_equal "Mine", mine.reload.name
            assert_equal({@review_focus.id => 20}, penalty_state(mine))
          end

          test "a wrongly typed setting is a 400 on create and update" do
            mine = make_ranking
            [{apply_list_dates_penalty: nil}, {apply_list_dates_penalty: 0}, {exponent: "2"}, {min_list_weight: 1.5}, {max_list_dates_penalty_age: "5"}].each do |settings|
              post "/api/v1/my/ranking_configurations", params: {name: "Bad", settings: settings}, as: :json, headers: @headers
              assert_api_response_conform(status: 400)
              assert_match(/settings\.#{settings.keys.first}/, json[:detail])
              patch "/api/v1/my/ranking_configurations/#{mine.id}", params: {settings: settings}, as: :json, headers: @headers
              assert_api_response_conform(status: 400)
            end
            assert_equal 1, @user.ranking_configurations.count
          end

          test "a nullable integer setting accepts null" do
            mine = make_ranking
            patch "/api/v1/my/ranking_configurations/#{mine.id}", params: {settings: {max_list_dates_penalty_age: nil}}, as: :json, headers: @headers
            assert_api_conform(status: 200)
          end

          test "a penalty id with a leading zero is a 400, not a silent no-op" do
            mine = make_ranking
            patch "/api/v1/my/ranking_configurations/#{mine.id}", params: {penalties: {"0#{@review_focus.id}" => {enabled: true, value: 9}}}, as: :json, headers: @headers
            assert_api_response_conform(status: 400)
            assert_empty mine.penalty_applications
          end

          test "update reads its penalty base under a row lock" do
            mine = make_ranking
            queries = capture_sql do
              patch "/api/v1/my/ranking_configurations/#{mine.id}", params: {penalties: {@review_focus.id.to_s => {value: 3}}}, as: :json, headers: @headers
            end
            assert_response :success
            lock = queries.index { |q| q.match?(/FROM "ranking_configurations".*FOR UPDATE/m) }
            base = queries.index { |q| q.include?(%(FROM "penalty_applications")) }
            assert lock, "expected a FOR UPDATE on ranking_configurations"
            assert lock < base, "the lock must come before the penalty base is read"
          end

          test "a penalty save that fails after the ranking saved rolls the whole update back" do
            mine = make_ranking
            PenaltyApplication.any_instance.stubs(:save!).raises(ActiveRecord::RecordInvalid.new(PenaltyApplication.new))

            patch "/api/v1/my/ranking_configurations/#{mine.id}", params: {name: "Changed", penalties: {@review_focus.id.to_s => {enabled: true, value: 5}}}, as: :json, headers: @headers
            assert_api_response_conform(status: 422)

            assert_equal "Mine", mine.reload.name
            assert_empty mine.penalty_applications
          end

          test "delete returns the ranking as it was and removes it" do
            mine = make_ranking

            delete "/api/v1/my/ranking_configurations/#{mine.id}", headers: @headers
            assert_api_conform(status: 200)

            assert_equal mine.id, json[:data][:id]
            assert_not ::RankingConfiguration.exists?(mine.id)
          end

          test "a read-only token cannot create" do
            post "/api/v1/my/ranking_configurations", params: {name: "Nope"}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY_READ)
            assert_api_conform(status: 403)

            assert_equal "insufficient_scope", json[:code]
          end

          test "a lapsed owner's token is refused by the authenticator" do
            mine = make_ranking
            @user.memberships.update_all(status: ::Membership.statuses.fetch("canceled"), current_period_end: 1.day.ago)

            patch "/api/v1/my/ranking_configurations/#{mine.id}", params: {name: "x"}, as: :json, headers: @headers
            assert_api_conform(status: 403)

            assert_equal "membership_required", json[:code]
          end

          test "the policy refuses a service account's write as membership_required" do
            service = users(:agent_runner_service_account)
            mine = make_ranking(user: service)
            token = "tg_#{"q" * 40}"
            ApiToken.create!(user: service, name: "svc", token_digest: Digest::SHA256.hexdigest(token), token_prefix: token[0, 12], scopes: ["books:read", "books:rankings:write"])

            patch "/api/v1/my/ranking_configurations/#{mine.id}", params: {name: "x"}, as: :json, headers: bearer(token)
            assert_api_conform(status: 403)
            assert_equal "membership_required", json[:code]
            assert_equal ::My::RankingConfigurationsController::MEMBERS_ONLY_ALERT, json[:detail]

            post "/api/v1/my/ranking_configurations", params: {name: "y"}, as: :json, headers: bearer(token)
            assert_api_response_conform(status: 403)
            assert_equal ::My::RankingConfigurationsController::MEMBERS_ONLY_CREATE_ALERT, json[:detail]
          end

          test "voter-count settings round-trip through create, show and update" do
            post "/api/v1/my/ranking_configurations", params: {name: "Fixed", start: "scratch", settings: {voter_count_full_credit: 100, voter_count_curve_exponent: 2.0}}, as: :json, headers: @headers
            assert_api_conform(status: 201)
            assert_equal 100, json[:data][:settings][:voter_count_full_credit]
            assert_equal 2.0, json[:data][:settings][:voter_count_curve_exponent]
            id = json[:data][:id]

            get "/api/v1/my/ranking_configurations/#{id}", headers: @headers
            assert_api_conform(status: 200)
            assert_equal 100, json[:data][:settings][:voter_count_full_credit]
            assert_equal 2.0, json[:data][:settings][:voter_count_curve_exponent]

            patch "/api/v1/my/ranking_configurations/#{id}", params: {settings: {voter_count_full_credit: nil}}, as: :json, headers: @headers
            assert_api_conform(status: 200)
            assert_nil json[:data][:settings][:voter_count_full_credit]
            assert json[:data][:needs_refresh]
          end

          test "voter-count settings refuse the wrong type with a 400 and an out-of-range value with a 422" do
            [{voter_count_full_credit: "100"}, {voter_count_full_credit: 2.5}, {voter_count_curve_exponent: nil}, {voter_count_curve_exponent: "2"}].each do |settings|
              post "/api/v1/my/ranking_configurations", params: {name: "Bad", settings: settings}, as: :json, headers: @headers
              assert_api_response_conform(status: 400)
              assert_match(/settings\.#{settings.keys.first}/, json[:detail])
            end
            {{voter_count_full_credit: 1} => /voter count full credit/i, {voter_count_curve_exponent: 0} => /voter count curve exponent/i}.each do |settings, message|
              post "/api/v1/my/ranking_configurations", params: {name: "Bad", settings: settings}, as: :json, headers: @headers
              assert_api_conform(status: 422)
              assert_match message, json[:detail]
            end
          end

          test "typical list length round-trips through create, show and update" do
            post "/api/v1/my/ranking_configurations", params: {name: "Length", start: "scratch", settings: {typical_list_length: 35}}, as: :json, headers: @headers
            assert_api_conform(status: 201)
            assert_equal 35, json[:data][:settings][:typical_list_length]
            id = json[:data][:id]

            get "/api/v1/my/ranking_configurations/#{id}", headers: @headers
            assert_api_conform(status: 200)
            assert_equal 35, json[:data][:settings][:typical_list_length]

            patch "/api/v1/my/ranking_configurations/#{id}", params: {settings: {typical_list_length: nil}}, as: :json, headers: @headers
            assert_api_conform(status: 200)
            assert_nil json[:data][:settings][:typical_list_length]
            assert json[:data][:needs_refresh]
          end

          test "typical list length refuses the wrong type with a 400 and an out-of-range value with a 422" do
            ["35", 2.5].each do |value|
              post "/api/v1/my/ranking_configurations", params: {name: "Bad", settings: {typical_list_length: value}}, as: :json, headers: @headers
              assert_api_response_conform(status: 400)
              assert_match(/settings\.typical_list_length/, json[:detail])
            end
            post "/api/v1/my/ranking_configurations", params: {name: "Bad", settings: {typical_list_length: 1}}, as: :json, headers: @headers
            assert_api_conform(status: 422)
            assert_match(/typical list length/i, json[:detail])
          end

          test "a ranking started from the official one copies its typical list length" do
            ::Books::RankingConfiguration.default_primary.update_columns(typical_list_length: 35)
            post "/api/v1/my/ranking_configurations", params: {name: "Copy"}, as: :json, headers: @headers
            assert_api_conform(status: 201)
            assert_equal 35, json[:data][:settings][:typical_list_length]
          end

          test "a ranking started from the official one copies its voter-count settings" do
            ::Books::RankingConfiguration.default_primary.update_columns(voter_count_full_credit: 100, voter_count_curve_exponent: 2.0)
            post "/api/v1/my/ranking_configurations", params: {name: "Copy"}, as: :json, headers: @headers
            assert_api_conform(status: 201)
            assert_equal 100, json[:data][:settings][:voter_count_full_credit]
            assert_equal 2.0, json[:data][:settings][:voter_count_curve_exponent]
          end
        end
      end
    end
  end
end
