require "test_helper"

module Admin
  module Books
    class RankingConfigurationsControllerTest < ActionDispatch::IntegrationTest
      setup do
        @admin_user = users(:admin_user)
        @regular_user = users(:regular_user)
        @rc = ranking_configurations(:books_global)
        host! Rails.application.config.domains[:books]
      end

      test "index redirects unauthenticated users" do
        get admin_books_ranking_configurations_path
        assert_redirected_to books_root_path
      end

      test "index redirects a regular user" do
        sign_in_as(@regular_user, stub_auth: true)
        get admin_books_ranking_configurations_path
        assert_redirected_to books_root_path
      end

      test "index allows an admin" do
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_ranking_configurations_path
        assert_response :success
      end

      test "index allows a books domain viewer to read" do
        @regular_user.domain_roles.create!(domain: :books, permission_level: :viewer)
        sign_in_as(@regular_user, stub_auth: true)
        get admin_books_ranking_configurations_path
        assert_response :success
      end

      test "show for an admin" do
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_ranking_configuration_path(@rc)
        assert_response :success
      end

      # Books::RankingConfiguration#supports_year_rollups? is true, unlike
      # Books::Authors::RankingConfiguration -- see the negative case in
      # Admin::Music::Artists::RankingConfigurationsControllerTest.
      test "offers Create Next Year's Configuration, which this domain supports" do
        assert @rc.supports_year_rollups?

        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_ranking_configuration_path(@rc)

        assert_response :success
        assert_match(/action_name=CreateNextYearConfiguration/, response.body)
      end

      test "index tolerates a sort-injection attempt" do
        sign_in_as(@admin_user, stub_auth: true)
        assert_nothing_raised do
          get admin_books_ranking_configurations_path(sort: "'; DROP TABLE ranking_configurations; --")
        end
        assert_response :success
      end

      test "creates a ranking configuration for an admin" do
        sign_in_as(@admin_user, stub_auth: true)
        assert_difference("::Books::RankingConfiguration.count", 1) do
          post admin_books_ranking_configurations_path, params: {ranking_configuration: {name: "New Books RC"}}
        end
        assert_redirected_to admin_books_ranking_configuration_path(::Books::RankingConfiguration.order(:id).last)
      end

      test "does not allow a books editor to create (manage required)" do
        @regular_user.domain_roles.create!(domain: :books, permission_level: :editor)
        sign_in_as(@regular_user, stub_auth: true)
        assert_no_difference("::Books::RankingConfiguration.count") do
          post admin_books_ranking_configurations_path, params: {ranking_configuration: {name: "Nope"}}
        end
      end

      test "update stores the voter-count full-credit number and curve exponent" do
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_ranking_configuration_path(@rc), params: {ranking_configuration: {voter_count_full_credit: "100", voter_count_curve_exponent: "2.0"}}
        @rc.reload
        assert_equal 100, @rc.voter_count_full_credit
        assert_equal 2.0, @rc.voter_count_curve_exponent.to_f
      end

      test "update with a blank full-credit number stores nil" do
        sign_in_as(@admin_user, stub_auth: true)
        @rc.update_columns(voter_count_full_credit: 100)
        patch admin_books_ranking_configuration_path(@rc), params: {ranking_configuration: {voter_count_full_credit: ""}}
        assert_nil @rc.reload.voter_count_full_credit
      end

      test "update rejects a full-credit number below 2 and stores nothing" do
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_ranking_configuration_path(@rc), params: {ranking_configuration: {voter_count_full_credit: "1"}}
        assert_response :unprocessable_entity
        assert_nil @rc.reload.voter_count_full_credit
      end

      test "update stores the typical list length, and a blank one as nil" do
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_ranking_configuration_path(@rc), params: {ranking_configuration: {typical_list_length: "35"}}
        assert_equal 35, @rc.reload.typical_list_length

        patch admin_books_ranking_configuration_path(@rc), params: {ranking_configuration: {typical_list_length: ""}}
        assert_nil @rc.reload.typical_list_length
      end

      test "update rejects a typical list length below 2 and stores nothing" do
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_ranking_configuration_path(@rc), params: {ranking_configuration: {typical_list_length: "1"}}
        assert_response :unprocessable_entity
        assert_nil @rc.reload.typical_list_length
      end

      test "permits year and secondary cutoff on update" do
        config = ranking_configurations(:books_year_2025)
        sign_in_as(@admin_user, stub_auth: true)

        patch admin_books_ranking_configuration_path(config), params: {
          ranking_configuration: {year: 2026, secondary_mapped_list_cutoff_limit: 250}
        }

        config.reload
        assert_equal 2026, config.year
        assert_equal 250, config.secondary_mapped_list_cutoff_limit
      end

      test "ignores mapped list ids on update since the generator owns them" do
        config = ranking_configurations(:books_year_2025)
        other = lists(:basic_list)
        sign_in_as(@admin_user, stub_auth: true)

        patch admin_books_ranking_configuration_path(config), params: {
          ranking_configuration: {primary_mapped_list_id: other.id}
        }

        assert_nil config.reload.primary_mapped_list_id
      end

      test "accepts the two new action names" do
        config = ranking_configurations(:books_year_2025)
        sign_in_as(@admin_user, stub_auth: true)
        GenerateDynamicListsJob.stubs(:perform_async)

        post execute_action_admin_books_ranking_configuration_path(config),
          params: {action_name: "GenerateDynamicLists"}
        assert_response :redirect

        post execute_action_admin_books_ranking_configuration_path(config),
          params: {action_name: "CreateNextYearConfiguration"}
        assert_response :redirect
      end

      test "show renders the CSV export card" do
        sign_in_as(@admin_user, stub_auth: true)
        CsvExport.create!(ranking_configuration: @rc, status: :failed, error_message: "disk full")

        get admin_books_ranking_configuration_path(@rc)

        assert_response :success
        assert_select "[data-testid=csv-export-card]" do
          assert_select "*", text: /Failed/
          assert_select "*", text: /disk full/
          assert_select "form[action=?]", execute_action_admin_books_ranking_configuration_path(@rc, action_name: "RegenerateCsvExport")
        end
      end

      test "RegenerateCsvExport is an allowed action" do
        sign_in_as(@admin_user, stub_auth: true)
        Services::CsvExports::RequestGenerate.expects(:call).with(ranking_configuration: @rc)
          .returns(Services::CsvExports::RequestGenerate::Result.new(success?: true, data: {}, errors: []))

        post execute_action_admin_books_ranking_configuration_path(@rc, action_name: "RegenerateCsvExport")

        assert_redirected_to admin_books_ranking_configuration_path(@rc)
      end

      test "RegenerateCsvExport is refused for a regular user" do
        sign_in_as(@regular_user, stub_auth: true)
        Services::CsvExports::RequestGenerate.expects(:call).never

        post execute_action_admin_books_ranking_configuration_path(@rc, action_name: "RegenerateCsvExport")

        assert_redirected_to books_root_path
      end

      test "ArchiveRanking archives the ranking under the typed name for an admin" do
        RankedItem.create!(item: books_books(:war_and_peace), ranking_configuration: @rc, rank: 1, score: 100)
        sign_in_as(@admin_user, stub_auth: true)

        assert_difference -> { ::Books::RankingArchive.count }, 1 do
          post execute_action_admin_books_ranking_configuration_path(@rc, action_name: "ArchiveRanking"),
            params: {name: "Manual"}
        end

        assert_redirected_to admin_books_ranking_configuration_path(@rc)
        assert_equal "Manual", ::Books::RankingArchive.order(:id).last.name
      end

      test "ArchiveRanking creates nothing for a books viewer" do
        RankedItem.create!(item: books_books(:war_and_peace), ranking_configuration: @rc, rank: 1, score: 100)
        @regular_user.domain_roles.create!(domain: :books, permission_level: :viewer)
        sign_in_as(@regular_user, stub_auth: true)

        assert_no_difference -> { ::Books::RankingArchive.count } do
          post execute_action_admin_books_ranking_configuration_path(@rc, action_name: "ArchiveRanking"),
            params: {name: "Manual"}
        end
      end

      test "an unlisted action name is still rejected" do
        sign_in_as(@admin_user, stub_auth: true)

        assert_no_difference -> { ::Books::RankingArchive.count } do
          post execute_action_admin_books_ranking_configuration_path(@rc, action_name: "ArchiveRankingX"),
            params: {name: "Manual"}
        end
        assert_response :bad_request
      end

      test "show offers the archive form to an admin on a global books configuration" do
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_ranking_configuration_path(@rc)

        assert_select "form[action=?]", execute_action_admin_books_ranking_configuration_path(@rc, action_name: "ArchiveRanking") do
          assert_select "input[name=name][required]"
        end
      end

      test "show omits the archive form for a viewer" do
        @regular_user.domain_roles.create!(domain: :books, permission_level: :viewer)
        sign_in_as(@regular_user, stub_auth: true)
        get admin_books_ranking_configuration_path(@rc)

        assert_response :success
        assert_select "form[action=?]", execute_action_admin_books_ranking_configuration_path(@rc, action_name: "ArchiveRanking"), count: 0
      end

      test "show answers for a global ranking, which has a prompt, and a member's, which has none" do
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_ranking_configuration_path(@rc)
        assert_response :success
        get admin_books_ranking_configuration_path(ranking_configurations(:books_user))
        assert_response :success
      end
    end
  end
end
