require "test_helper"

module Admin
  class RankedListsControllerTest < ActionDispatch::IntegrationTest
    setup do
      @admin_user = users(:admin_user)
      @regular_user = users(:regular_user)
      @album_config = ranking_configurations(:music_albums_global)
      @song_config = ranking_configurations(:music_songs_global)
      @album_list = lists(:music_albums_list)
      @song_list = lists(:music_songs_list)

      @album_config.ranked_lists.destroy_all
      @song_config.ranked_lists.destroy_all

      host! Rails.application.config.domains[:music]
      sign_in_as(@admin_user, stub_auth: true)
    end

    test "should get index with ranked lists" do
      RankedList.create!(ranking_configuration: @album_config, list: @album_list, weight: 78.5)

      get admin_ranking_configuration_ranked_lists_path(@album_config)
      assert_response :success
      assert_match @album_list.name, response.body
    end

    test "should get index without ranked lists" do
      get admin_ranking_configuration_ranked_lists_path(@album_config)
      assert_response :success
      assert_match "No lists included", response.body
    end

    test "should create ranked_list successfully" do
      assert_difference "RankedList.count", 1 do
        post admin_ranking_configuration_ranked_lists_path(@album_config),
          params: {ranked_list: {list_id: @album_list.id}},
          as: :turbo_stream
      end

      assert_response :success
      assert_match "List added successfully", response.body
    end

    test "should create ranked_list and return turbo stream with 3 replacements" do
      post admin_ranking_configuration_ranked_lists_path(@album_config),
        params: {ranked_list: {list_id: @album_list.id}},
        as: :turbo_stream

      assert_response :success
      assert_turbo_stream action: :replace, target: "flash"
      assert_turbo_stream action: :replace, target: "ranked_lists_list"
      assert_turbo_stream action: :replace, target: "add_list_to_configuration_modal"
    end

    test "should prevent duplicate list addition" do
      RankedList.create!(ranking_configuration: @album_config, list: @album_list)

      assert_no_difference "RankedList.count" do
        post admin_ranking_configuration_ranked_lists_path(@album_config),
          params: {ranked_list: {list_id: @album_list.id}},
          as: :turbo_stream
      end

      assert_response :unprocessable_entity
      assert_match "only be added once", response.body
    end

    test "should get show with calculated_weight_details" do
      ranked_list = RankedList.create!(
        ranking_configuration: @album_config,
        list: @album_list,
        weight: 78.5,
        calculated_weight_details: {
          "timestamp" => "2025-01-15T12:00:00Z",
          "base_values" => {"base_weight" => 100, "minimum_weight" => 10},
          "penalties" => [{"penalty_name" => "Test Penalty", "value" => 15.0}]
        }
      )

      get admin_ranked_list_path(ranked_list)
      assert_response :success
      assert_match "Test Penalty", response.body
    end

    test "should get show handles NULL calculated_weight_details" do
      ranked_list = RankedList.create!(
        ranking_configuration: @album_config,
        list: @album_list,
        weight: nil,
        calculated_weight_details: nil
      )

      get admin_ranked_list_path(ranked_list)
      assert_response :success
      assert_match "Weight has not been calculated yet", response.body
    end

    test "should destroy ranked_list successfully" do
      ranked_list = RankedList.create!(ranking_configuration: @album_config, list: @album_list)

      assert_difference "RankedList.count", -1 do
        delete admin_ranked_list_path(ranked_list), as: :turbo_stream
      end

      assert_response :success
      assert_match "List removed successfully", response.body
    end

    test "should destroy ranked_list and return turbo stream with 3 replacements" do
      ranked_list = RankedList.create!(ranking_configuration: @album_config, list: @album_list)

      delete admin_ranked_list_path(ranked_list), as: :turbo_stream

      assert_response :success
      assert_turbo_stream action: :replace, target: "flash"
      assert_turbo_stream action: :replace, target: "ranked_lists_list"
      assert_turbo_stream action: :replace, target: "add_list_to_configuration_modal"
    end

    test "should enforce admin authorization on create" do
      sign_in_as(@regular_user, stub_auth: true)

      assert_no_difference "RankedList.count" do
        post admin_ranking_configuration_ranked_lists_path(@album_config),
          params: {ranked_list: {list_id: @album_list.id}},
          as: :turbo_stream
      end

      assert_redirected_to music_root_path
    end

    test "should enforce admin authorization on destroy" do
      ranked_list = RankedList.create!(ranking_configuration: @album_config, list: @album_list)
      sign_in_as(@regular_user, stub_auth: true)

      assert_no_difference "RankedList.count" do
        delete admin_ranked_list_path(ranked_list), as: :turbo_stream
      end

      assert_redirected_to music_root_path
    end

    test "should validate media type compatibility - matching type works" do
      assert_difference "RankedList.count", 1 do
        post admin_ranking_configuration_ranked_lists_path(@album_config),
          params: {ranked_list: {list_id: @album_list.id}},
          as: :turbo_stream
      end

      assert_response :success
    end

    test "should validate media type compatibility - mismatched type fails" do
      assert_no_difference "RankedList.count" do
        post admin_ranking_configuration_ranked_lists_path(@album_config),
          params: {ranked_list: {list_id: @song_list.id}},
          as: :turbo_stream
      end

      assert_response :unprocessable_entity
      assert_match "must be a Music::Albums::List", response.body
    end

    test "should work for album ranking configurations" do
      post admin_ranking_configuration_ranked_lists_path(@album_config),
        params: {ranked_list: {list_id: @album_list.id}},
        as: :turbo_stream

      assert_response :success
      assert_equal @album_list, RankedList.last.list
    end

    test "should work for song ranking configurations" do
      post admin_ranking_configuration_ranked_lists_path(@song_config),
        params: {ranked_list: {list_id: @song_list.id}},
        as: :turbo_stream

      assert_response :success
      assert_equal @song_list, RankedList.last.list
    end

    test "should allow access to a books ranking configuration for a user with only a books domain role" do
      books_config = ranking_configurations(:books_global)
      @regular_user.domain_roles.create!(domain: :books, permission_level: :viewer)
      sign_in_as(@regular_user, stub_auth: true)

      get admin_ranking_configuration_ranked_lists_path(books_config)

      assert_response :success
    end

    test "should allow access to a games ranking configuration for a user with only a games domain role" do
      games_config = ranking_configurations(:games_global)
      @regular_user.domain_roles.create!(domain: :games, permission_level: :viewer)
      sign_in_as(@regular_user, stub_auth: true)

      get admin_ranking_configuration_ranked_lists_path(games_config)

      assert_response :success
    end

    test "denies a music domain viewer from creating a ranked list" do
      @regular_user.domain_roles.create!(domain: :music, permission_level: :viewer)
      sign_in_as(@regular_user, stub_auth: true)

      assert_no_difference "RankedList.count" do
        post admin_ranking_configuration_ranked_lists_path(@album_config),
          params: {ranked_list: {list_id: @album_list.id}}, as: :turbo_stream
      end
      assert_redirected_to music_root_path
    end

    test "denies a music domain viewer from destroying a ranked list" do
      ranked_list = RankedList.create!(ranking_configuration: @album_config, list: @album_list, weight: 50)
      @regular_user.domain_roles.create!(domain: :music, permission_level: :viewer)
      sign_in_as(@regular_user, stub_auth: true)

      assert_no_difference "RankedList.count" do
        delete admin_ranked_list_path(ranked_list), as: :turbo_stream
      end
      assert_redirected_to music_root_path
    end

    test "allows a music domain editor to create a ranked list" do
      sign_in_as(users(:contractor_user), stub_auth: true) # music editor

      assert_difference "RankedList.count", 1 do
        post admin_ranking_configuration_ranked_lists_path(@album_config),
          params: {ranked_list: {list_id: @album_list.id}}, as: :turbo_stream
      end
      assert_response :success
    end

    test "show links back to the games ranking configuration, not the music root" do
      games_ranked_list = ranked_lists(:games_ranked_list)
      games_config = ranking_configurations(:games_global)

      get admin_ranked_list_path(games_ranked_list)

      assert_response :success
      assert_select "a[href=?]", admin_games_ranking_configuration_path(games_config),
        text: "← Back to Ranking Configuration"
    end

    # The Rankings card on the admin list page.

    test "for_list renders the list's rankings frame for an admin" do
      on_books_host

      get admin_list_ranked_lists_path(lists(:books_list))

      assert_response :success
    end

    test "for_list has no frame-trapped links" do
      on_books_host

      assert_no_frame_trapped_links admin_list_ranked_lists_path(lists(:books_list))
    end

    test "for_list allows a books viewer" do
      on_books_host
      @regular_user.domain_roles.create!(domain: :books, permission_level: :viewer)
      sign_in_as(@regular_user, stub_auth: true)

      get admin_list_ranked_lists_path(lists(:books_list))

      assert_response :success
    end

    test "for_list denies a user with only a music role on a books list" do
      on_books_host
      @regular_user.domain_roles.create!(domain: :music, permission_level: :editor)
      sign_in_as(@regular_user, stub_auth: true)

      get admin_list_ranked_lists_path(lists(:books_list))

      assert_response :redirect
    end

    test "destroy with return_to=list redraws the list's frame" do
      on_books_host
      ranked_list = ranked_lists(:books_ranked_list)

      assert_difference "RankedList.count", -1 do
        delete admin_ranked_list_path(ranked_list, return_to: "list"), as: :turbo_stream
      end

      assert_response :success
      assert_turbo_stream action: :replace, target: "flash"
      assert_turbo_stream action: :replace, target: "list_ranked_lists"
    end

    test "destroy with return_to=list as HTML redirects to the list's admin page" do
      on_books_host
      ranked_list = ranked_lists(:books_ranked_list)

      delete admin_ranked_list_path(ranked_list, return_to: "list")

      assert_redirected_to admin_books_list_path(lists(:books_list))
    end

    # Only for_list authorizes against the list's domain. A list_id smuggled onto
    # any other action must not let a user pick which domain they are checked in.

    test "destroy ignores an injected list_id from another domain" do
      ranked_list = RankedList.create!(ranking_configuration: @album_config, list: @album_list)
      @regular_user.domain_roles.create!(domain: :books, permission_level: :editor)
      sign_in_as(@regular_user, stub_auth: true)

      assert_no_difference "RankedList.count" do
        delete admin_ranked_list_path(ranked_list, list_id: lists(:books_list).id), as: :turbo_stream
      end
      assert_response :redirect
    end

    test "create ignores an injected list_id from another domain" do
      @regular_user.domain_roles.create!(domain: :books, permission_level: :editor)
      sign_in_as(@regular_user, stub_auth: true)

      assert_no_difference "RankedList.count" do
        post admin_ranking_configuration_ranked_lists_path(@album_config, list_id: lists(:books_list).id),
          params: {ranked_list: {list_id: @album_list.id}}, as: :turbo_stream
      end
      assert_response :redirect
    end

    test "index ignores an injected list_id from another domain" do
      @regular_user.domain_roles.create!(domain: :books, permission_level: :viewer)
      sign_in_as(@regular_user, stub_auth: true)

      get admin_ranking_configuration_ranked_lists_path(@album_config, list_id: lists(:books_list).id)

      assert_response :redirect
    end

    private

    # The session cookie is per host, so switching hosts means signing in again.
    def on_books_host
      host! Rails.application.config.domains[:books]
      sign_in_as(@admin_user, stub_auth: true)
    end
  end
end
