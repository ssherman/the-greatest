require "test_helper"
require "active_record/testing/query_assertions"

class MyListsControllerTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions

  BOM = "\uFEFF"

  setup do
    @user = users(:regular_user)
    @albums_favorites = user_lists(:regular_user_music_albums_favorites)
    @albums_listened = user_lists(:regular_user_music_albums_listened)
    @custom_albums = user_lists(:regular_user_custom_albums)
    host! Rails.application.config.domains[:music]
  end

  # --- index / dashboard ---

  test "anonymous request to the dashboard redirects to /" do
    get my_lists_path
    assert_redirected_to "/"
  end

  test "dashboard lists only the current domain's lists, defaults first then custom" do
    sign_in_as(@user, stub_auth: true)
    get my_lists_path
    assert_response :success

    body = response.body
    assert_includes body, "Favorite Albums"
    assert_includes body, "Listened To" # apostrophe is HTML-escaped in the title
    assert_includes body, "Favorite Songs"
    assert_includes body, "My Desert Island Picks"
    refute_includes body, "Favorite Games" # games list excluded on music domain

    # defaults first (albums then songs, by list_type), custom last
    positions = ["Favorite Albums", "Listened To", "Favorite Songs", "My Desert Island Picks"]
      .map { |name| body.index(name) }
    assert_equal positions, positions.sort
  end

  test "dashboard renders accurate item counts" do
    sign_in_as(@user, stub_auth: true)
    get my_lists_path
    # Favorite Albums has 3 items in the fixtures
    assert_includes response.body, "3 items"
  end

  test "dashboard counts come from a single grouped query (no per-row count)" do
    sign_in_as(@user, stub_auth: true)
    queries = []
    callback = ->(_n, _s, _f, _i, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      get my_lists_path
    end
    count_queries = queries.select { |sql| sql.include?("COUNT(") && sql.include?("user_list_items") }
    assert_operator count_queries.size, :<=, 1, "expected at most one grouped count query"
  end

  test "dashboard selects the games layout on the games domain" do
    host! Rails.application.config.domains[:games]
    sign_in_as(@user, stub_auth: true)
    get my_lists_path
    assert_response :success
    assert_includes response.body, 'data-theme="abyss"' # games layout marker
    assert_includes response.body, "Favorite Games"
  end

  test "dashboard selects the music layout on the music domain" do
    sign_in_as(@user, stub_auth: true)
    get my_lists_path
    assert_includes response.body, 'data-theme="light"' # music layout marker
  end

  test "unknown host renders the books layout (detect_current_domain defaults to :books)" do
    host! "unknown.example.com"
    sign_in_as(@user, stub_auth: true)
    get my_lists_path
    assert_response :success
    assert_includes response.body, 'data-theme="books"'
  end

  test "dashboard responses are never cached" do
    sign_in_as(@user, stub_auth: true)
    get my_lists_path
    assert_includes response.headers["Cache-Control"].to_s, "no-store"
    assert_includes response.headers["Cache-Control"].to_s, "private"
  end

  # --- show ---

  test "owner can view their list" do
    sign_in_as(@user, stub_auth: true)
    get my_list_path(@albums_favorites)
    assert_response :success
    assert_includes response.body, "Favorite Albums"
  end

  test "show wraps the item count and list in the list_items turbo frame so adds reload only it" do
    sign_in_as(@user, stub_auth: true)
    get my_list_path(@albums_favorites)
    assert_response :success
    assert_select "turbo-frame#list_items [data-testid='list-item-count']"
  end

  test "non-owner gets a 404" do
    host! Rails.application.config.domains[:games]
    sign_in_as(@user, stub_auth: true)
    get my_list_path(user_lists(:admin_user_games_favorites))
    assert_response :not_found
  end

  test "viewing a list from another domain 404s instead of rendering in the wrong layout" do
    # @albums_favorites is a music list; request it on the games host.
    host! Rails.application.config.domains[:games]
    sign_in_as(@user, stub_auth: true)
    get my_list_path(@albums_favorites)
    assert_response :not_found
  end

  test "owner can view a games list on the games host" do
    host! Rails.application.config.domains[:games]
    sign_in_as(@user, stub_auth: true)
    get my_list_path(user_lists(:regular_user_games_favorites))
    assert_response :success
  end

  test "legacy /user_lists/:id alias renders the list for its owner" do
    sign_in_as(@user, stub_auth: true)
    get user_list_path(@albums_favorites)
    assert_response :success
    assert_includes response.body, "Favorite Albums"
  end

  test "legacy /user_lists/:id alias 404s for a non-owner" do
    host! Rails.application.config.domains[:games]
    sign_in_as(@user, stub_auth: true)
    get user_list_path(user_lists(:admin_user_games_favorites))
    assert_response :not_found
  end

  test "anonymous show 404s on a private list" do
    get my_list_path(@albums_favorites)
    assert_response :not_found
  end

  test "switching view_mode persists it on the list and re-renders" do
    sign_in_as(@user, stub_auth: true)
    get my_list_path(@albums_favorites, view_mode: "table_view")
    assert_response :success
    assert_equal "table_view", @albums_favorites.reload.view_mode

    # subsequent visit with no param renders the persisted mode
    get my_list_path(@albums_favorites)
    assert_equal "table_view", @albums_favorites.reload.view_mode
  end

  test "a list_view param falls back to the stored view mode and is not persisted" do
    sign_in_as(@user, stub_auth: true)
    get my_list_path(@albums_favorites, view_mode: "list_view")
    assert_response :success
    assert_equal "grid_view", @albums_favorites.reload.view_mode
  end

  test "a list that has never had a view mode set lands on grid" do
    sign_in_as(@user, stub_auth: true)
    assert_equal "grid_view", @albums_favorites.view_mode

    get my_list_path(@albums_favorites)
    assert_response :success
    assert_equal "grid_view", @albums_favorites.reload.view_mode
  end

  test "both view modes render for an albums list" do
    sign_in_as(@user, stub_auth: true)
    %w[table_view grid_view].each do |mode|
      get my_list_path(@albums_favorites, view_mode: mode)
      assert_response :success, "view_mode #{mode} failed"
    end
  end

  test "table view renders for a songs list" do
    sign_in_as(@user, stub_auth: true)
    get my_list_path(user_lists(:regular_user_music_songs_favorites), view_mode: "table_view")
    assert_response :success
  end

  test "grid view renders for a songs list (tabular fallback)" do
    sign_in_as(@user, stub_auth: true)
    get my_list_path(user_lists(:regular_user_music_songs_favorites), view_mode: "grid_view")
    assert_response :success
  end

  test "games list renders both view modes on the games domain" do
    host! Rails.application.config.domains[:games]
    sign_in_as(@user, stub_auth: true)
    %w[table_view grid_view].each do |mode|
      get my_list_path(user_lists(:regular_user_games_favorites), view_mode: mode)
      assert_response :success, "games view_mode #{mode} failed"
    end
  end

  test "completed_on displays read-only on a completed_on_enabled list" do
    sign_in_as(@user, stub_auth: true)
    get my_list_path(@albums_listened, view_mode: "table_view")
    assert_response :success
    assert_includes response.body, "Listened" # column header
    assert_includes response.body, "Feb 1, 2026"
  end

  test "an owner edits Books Read completion dates from the table; the grid shows quiet text" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_read)
    item = user_list_items(:regular_user_books_item_3)
    sign_in_as(@user, stub_auth: true)

    get my_list_path(list, view_mode: "table_view")
    assert_response :success
    assert_select "dialog#completion-date-dialog", count: 1
    assert_select "button[data-action='user-list-completion#open'][data-item-id='#{item.id}'][data-item-title='#{item.listable.title}'][data-completed-on='2026-01-20']", count: 1

    get my_list_path(list, view_mode: "grid_view")
    assert_response :success
    assert_select "button[data-action='user-list-completion#open']", count: 0
  end

  test "the completion-date controller scopes the read-list triggers and singleton dialog" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_read)
    item = user_list_items(:regular_user_books_item_3)
    sign_in_as(@user, stub_auth: true)

    get my_list_path(list, view_mode: "table_view")

    assert_response :success
    assert_select "[data-controller='user-list-completion']", count: 1 do
      assert_select "turbo-frame#list_items button[data-action='user-list-completion#open'][data-item-id='#{item.id}']", count: 1
      assert_select "dialog#completion-date-dialog[data-user-list-completion-target='dialog']", count: 1
    end
  end

  test "completion-date editor is absent from non-capable Books lists" do
    host! Rails.application.config.domains[:books]
    sign_in_as(@user, stub_auth: true)

    [user_lists(:regular_user_books_favorites), reading_books_list].each do |list|
      get my_list_path(list)

      assert_response :success
      assert_select "dialog#completion-date-dialog", count: 0
      assert_select "button[data-action='user-list-completion#open']", count: 0
    end
  end

  test "a non-owner cannot see the completion-date editor on a public Books Read list" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_read)
    list.update!(public: true)
    sign_in_as(users(:admin_user), stub_auth: true)

    get my_list_path(list)

    assert_response :success
    assert_select "dialog#completion-date-dialog", count: 0
    assert_select "button[data-action='user-list-completion#open']", count: 0
  end

  # --- ranking sort ---

  test "sort=ranking orders by primary ranking with unranked items last" do
    config = ranking_configurations(:music_albums_global)
    RankedItem.create!(ranking_configuration: config, item: music_albums(:abbey_road), rank: 1)
    RankedItem.create!(ranking_configuration: config, item: music_albums(:dark_side_of_the_moon), rank: 5)
    # thriller intentionally left unranked

    sign_in_as(@user, stub_auth: true)
    get my_list_path(@albums_favorites, view_mode: "table_view", sort: "ranking")
    assert_response :success

    assert_equal [
      music_albums(:abbey_road).id,
      music_albums(:dark_side_of_the_moon).id,
      music_albums(:thriller).id # unranked, last
    ], rendered_listable_ids(@albums_favorites)
  end

  test "default sort=position orders by stored position" do
    sign_in_as(@user, stub_auth: true)
    get my_list_path(@albums_favorites, view_mode: "table_view")
    assert_response :success
    assert_equal [
      music_albums(:dark_side_of_the_moon).id,
      music_albums(:abbey_road).id,
      music_albums(:thriller).id
    ], rendered_listable_ids(@albums_favorites)
  end

  test "sort=added lists the newest item first" do
    user_list_items(:regular_user_fav_album_2).update_column(:created_at, 1.hour.from_now)

    sign_in_as(@user, stub_auth: true)
    get my_list_path(@albums_favorites, view_mode: "table_view", sort: "added")
    assert_response :success

    assert_equal [
      music_albums(:abbey_road).id,
      music_albums(:thriller).id,
      music_albums(:dark_side_of_the_moon).id
    ], rendered_listable_ids(@albums_favorites)
  end

  test "an unknown sort falls back to position" do
    sign_in_as(@user, stub_auth: true)
    get my_list_path(@albums_favorites, view_mode: "table_view", sort: "bogus")
    assert_response :success

    assert_equal [
      music_albums(:dark_side_of_the_moon).id,
      music_albums(:abbey_road).id,
      music_albums(:thriller).id
    ], rendered_listable_ids(@albums_favorites)
  end

  test "sort=ranking degrades to position and hides the option when no primary config exists" do
    Music::Albums::RankingConfiguration.stubs(:default_primary).returns(nil)
    sign_in_as(@user, stub_auth: true)
    get my_list_path(@albums_favorites, view_mode: "table_view", sort: "ranking")
    assert_response :success
    # degrades to position order
    assert_equal [
      music_albums(:dark_side_of_the_moon).id,
      music_albums(:abbey_road).id,
      music_albums(:thriller).id
    ], rendered_listable_ids(@albums_favorites)
    # the Ranking toolbar option is hidden
    assert_select "a", text: "Ranking", count: 0
  end

  # --- CSV ---

  test "show renders the download button as a plain link" do
    sign_in_as(@user, stub_auth: true)
    get my_list_path(@albums_listened)

    assert_select "a[data-testid=download-csv][href*='.csv'][aria-label='Download CSV']"
    assert_select "dialog#csv_export_modal", count: 0
  end

  test "csv download is BOM-prefixed with per-listable columns and a sanitized filename" do
    sign_in_as(@user, stub_auth: true)
    get my_list_path(@albums_listened, format: :csv)
    assert_response :success
    assert_includes response.media_type, "text/csv"

    body = response.body
    assert body.start_with?(BOM), "expected a UTF-8 BOM prefix"
    header = body.delete_prefix(BOM).lines.first
    assert_includes header, "Position"
    assert_includes header, "Title"
    assert_includes header, "Artists"
    assert_includes header, "Completed On"
    assert_includes body, "2026-02-01" # completed_on value

    expected = "#{@albums_listened.name.parameterize}-#{Date.current.iso8601}.csv"
    assert_includes response.headers["Content-Disposition"].to_s, expected
  end

  test "songs csv omits the Completed On column" do
    sign_in_as(@user, stub_auth: true)
    get my_list_path(user_lists(:regular_user_music_songs_favorites), format: :csv)
    assert_response :success
    header = response.body.delete_prefix(BOM).lines.first
    refute_includes header, "Completed On"
  end

  # --- pagination ---

  test "list pagination is path-based" do
    sign_in_as(@user, stub_auth: true)

    get "/my/lists/#{@albums_favorites.id}"

    assert_equal "/my/lists/#{@albums_favorites.id}/page/2", @controller.view_assigns["pagy"].page_url(2)
  end

  test "resolves a path-based page" do
    seed_list_items(@albums_favorites, 100)
    sign_in_as(@user, stub_auth: true)

    get "/my/lists/#{@albums_favorites.id}/page/2"

    assert_response :success
    assert_equal 2, @controller.view_assigns["pagy"].page
  end

  test "query-string pagination still resolves the page" do
    seed_list_items(@albums_favorites, 100)
    sign_in_as(@user, stub_auth: true)

    get "/my/lists/#{@albums_favorites.id}?page=2"

    assert_response :success
    assert_equal 2, @controller.view_assigns["pagy"].page
  end

  test "404s for a page past the last page" do
    sign_in_as(@user, stub_auth: true)

    get "/my/lists/#{@albums_favorites.id}/page/999999"

    assert_response :not_found
  end

  test "dashboard backfills missing default lists for the current domain" do
    host! Rails.application.config.domains[:books]
    sign_in_as(@user, stub_auth: true)

    assert_difference -> { @user.user_lists.where(type: "Books::UserList").count }, 2 do
      get my_lists_path
    end
    assert_response :success
  end

  # --- books domain ---

  test "dashboard selects the books layout on the books domain" do
    host! Rails.application.config.domains[:books]
    sign_in_as(@user, stub_auth: true)
    get my_lists_path
    assert_response :success
    assert_includes response.body, 'data-theme="books"'
  end

  test "books layout carries the My Books hydration hook, state controller, and modal" do
    host! Rails.application.config.domains[:books]
    sign_in_as(@user, stub_auth: true)
    get my_lists_path
    assert_response :success

    assert_includes response.body, 'data-controller="user-list-state membership-state contact--form books--ads"'
    assert_includes response.body, 'id="navbar_my_books"'
    refute_includes response.body, 'id="navbar_my_lists"'
    assert_includes response.body, 'id="user_list_modal"'
    assert_includes response.body, 'id="user-list-icons"'
  end

  test "music and games layouts retain the My Lists hydration hook" do
    [Rails.application.config.domains[:music], Rails.application.config.domains[:games]].each do |domain|
      host! domain
      sign_in_as(@user, stub_auth: true)
      get my_lists_path

      assert_response :success
      assert_includes response.body, 'id="navbar_my_lists"'
    end
  end

  test "show renders a books list on the books domain" do
    host! Rails.application.config.domains[:books]
    sign_in_as(@user, stub_auth: true)
    get my_list_path(user_lists(:regular_user_books_favorites))
    assert_response :success
  end

  test "a books list 404s on the music domain" do
    sign_in_as(@user, stub_auth: true)
    get my_list_path(user_lists(:regular_user_books_favorites))
    assert_response :not_found
  end

  test "books CSV uses an Authors column and first_published_year" do
    host! Rails.application.config.domains[:books]
    sign_in_as(@user, stub_auth: true)
    get my_list_path(user_lists(:regular_user_books_favorites), format: :csv)
    assert_response :success

    rows = CSV.parse(response.body.delete_prefix(BOM))
    assert_equal ["Position", "Title", "Authors", "Year"], rows.first
    assert_equal ["1", "War and Peace", "Leo Tolstoy", "1869"], rows.second
  end

  test "books CSV adds a Completed On column on a read list" do
    host! Rails.application.config.domains[:books]
    sign_in_as(@user, stub_auth: true)
    get my_list_path(user_lists(:regular_user_books_read), format: :csv)
    assert_response :success

    rows = CSV.parse(response.body.delete_prefix(BOM))
    assert_equal ["Position", "Title", "Authors", "Year", "Completed On"], rows.first
    assert_equal "2026-01-20", rows.second.last
  end

  test "books grid view author loading does not scale with item count" do
    host! Rails.application.config.domains[:books]
    sign_in_as(@user, stub_auth: true)
    list = user_lists(:regular_user_books_favorites)

    author_queries = ->(sql_log) { sql_log.count { |sql| sql.include?("books_book_authors") } }

    two_item_log = capture_sql { get my_list_path(list, view_mode: "grid_view") }
    assert_response :success

    list.user_list_items.create!(listable: books_books(:of_mice_and_men))
    list.user_list_items.create!(listable: books_books(:cannery_row))
    ActiveRecord::Base.connection.clear_query_cache

    four_item_log = capture_sql { get my_list_path(list, view_mode: "grid_view") }
    assert_response :success

    assert_equal author_queries.call(two_item_log), author_queries.call(four_item_log),
      "author queries scaled with item count — listable_display_includes is no longer preloading authors"
  end

  # --- public viewing ---

  test "anonymous viewer can read a public list" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_favorites)
    list.update!(public: true)

    get my_list_path(list)
    assert_response :success
  end

  test "a list with an item whose book is gone still shows its other items, to the owner and to the public" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_read)
    list.update!(public: true)
    gone = list.user_list_items.create!(listable: books_books(:cannery_row))
    kept = list.user_list_items.create!(listable: books_books(:of_mice_and_men))
    gone.update_columns(listable_id: 0)

    [@user, nil].each do |viewer|
      viewer ? sign_in_as(viewer, stub_auth: true) : reset!
      host! Rails.application.config.domains[:books]
      %w[grid_view table_view].each do |view_mode|
        get my_list_path(list, view_mode: view_mode)
        assert_response :success, "#{viewer ? "owner" : "public"} #{view_mode}"
        assert_includes response.body, %(data-listable-id="#{kept.listable_id}")
        assert_not_includes response.body, %(data-listable-id="0")
      end
    end
  end

  test "a public music list with an item whose album is gone still shows" do
    @albums_favorites.update!(public: true)
    gone = @albums_favorites.user_list_items.first
    gone.update_columns(listable_id: 0)

    %w[grid_view table_view].each do |view_mode|
      get my_list_path(@albums_favorites, view_mode: view_mode)
      assert_response :success, view_mode
    end
  end

  test "the edit page still lists an item whose book is gone, so its owner can remove it" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_read)
    gone = list.user_list_items.create!(listable: books_books(:cannery_row))
    gone.update_columns(listable_id: 0)
    sign_in_as(@user, stub_auth: true)

    get edit_my_list_path(list)

    assert_response :success
    assert_select "#user_list_item_#{gone.id} form[action='#{my_list_item_path(list, gone)}']"
  end

  test "anonymous viewer gets 404 on a private list" do
    host! Rails.application.config.domains[:books]
    get my_list_path(user_lists(:regular_user_books_favorites))
    assert_response :not_found
  end

  test "non-owner gets 404 on someone else's private list" do
    host! Rails.application.config.domains[:books]
    sign_in_as(users(:admin_user), stub_auth: true)

    get my_list_path(user_lists(:regular_user_books_favorites))
    assert_response :not_found
  end

  test "anonymous viewer gets 404 on a private list's csv" do
    host! Rails.application.config.domains[:books]
    get my_list_path(user_lists(:regular_user_books_favorites), format: :csv)
    assert_response :not_found
  end

  test "non-owner gets 404 on a private list's csv" do
    host! Rails.application.config.domains[:books]
    sign_in_as(users(:admin_user), stub_auth: true)

    get my_list_path(user_lists(:regular_user_books_favorites), format: :csv)
    assert_response :not_found
  end

  test "anonymous viewer gets 404 on the legacy alias for a private list" do
    host! Rails.application.config.domains[:books]
    get user_list_path(user_lists(:regular_user_books_favorites))
    assert_response :not_found
  end

  test "anonymous viewer can read a public list via the legacy alias" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_favorites)
    list.update!(public: true)

    get user_list_path(list)
    assert_response :success
  end

  test "non-owner reading a public list gets no add box and no backlink" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_favorites)
    list.update!(public: true)
    sign_in_as(users(:admin_user), stub_auth: true)

    get my_list_path(list)
    assert_response :success
    assert_no_match(/data-testid="add-item-search"/, response.body)
    assert_no_match(/data-testid="back-to-lists"/, response.body)
  end

  test "owner still gets the add box and backlink" do
    host! Rails.application.config.domains[:books]
    sign_in_as(@user, stub_auth: true)

    get my_list_path(user_lists(:regular_user_books_favorites))
    assert_response :success
    assert_match(/data-testid="add-item-search"/, response.body)
    assert_match(/data-testid="back-to-lists"/, response.body)
  end

  test "a non-owner's view_mode param does not persist to the list" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_favorites)
    list.update!(public: true, view_mode: :table_view)
    sign_in_as(users(:admin_user), stub_auth: true)

    get my_list_path(list, view_mode: "grid_view")
    assert_response :success
    assert_equal "table_view", list.reload.view_mode
  end

  test "an owner's view_mode param does persist" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_favorites)
    list.update!(view_mode: :table_view)
    sign_in_as(@user, stub_auth: true)

    get my_list_path(list, view_mode: "grid_view")
    assert_equal "grid_view", list.reload.view_mode
  end

  test "CSV download works for a public list read by a non-owner" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_favorites)
    list.update!(public: true)
    sign_in_as(users(:admin_user), stub_auth: true)

    get my_list_path(list, format: :csv)
    assert_response :success
  end

  test "public list pages are never cached" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_favorites)
    list.update!(public: true)

    get my_list_path(list)
    assert_match(/no-store/, response.headers["Cache-Control"])
  end

  test "the dashboard still requires sign-in" do
    host! Rails.application.config.domains[:books]
    get my_lists_path
    assert_redirected_to "/"
  end

  test "a public list read by a non-owner shows the owner's display name" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_favorites)
    list.update!(public: true)
    list.user.update!(display_name: "Ada Lovelace")
    sign_in_as(users(:admin_user), stub_auth: true)

    get my_list_path(list)
    assert_match(/Ada Lovelace/, response.body)
  end

  test "attribution is omitted when the owner has no display name" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_favorites)
    list.update!(public: true)
    list.user.update_column(:display_name, nil)
    sign_in_as(users(:admin_user), stub_auth: true)

    get my_list_path(list)
    assert_response :success
    assert_no_match(/list-owner/, response.body)
    assert_no_match(Regexp.new(Regexp.escape(list.user.email)), response.body)
    assert_no_match(Regexp.new(Regexp.escape(list.user.name)), response.body)
  end

  test "the owner does not see attribution on their own list" do
    host! Rails.application.config.domains[:books]
    sign_in_as(@user, stub_auth: true)

    get my_list_path(user_lists(:regular_user_books_favorites))
    assert_response :success
    assert_no_match(/list-owner/, response.body)
  end

  test "a provisional book on a public Books list is hidden from other viewers" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_read)
    list.update!(public: true)
    provisional = ::Books::Book.create!(title: "An Unapproved Import", provisional: true)
    hidden = list.user_list_items.create!(listable: provisional)
    shown = list.user_list_items.create!(listable: books_books(:war_and_peace))

    get user_list_path(list)

    assert_response :success
    item_ids = @controller.view_assigns["items"].map(&:id)
    assert_includes item_ids, shown.id
    refute_includes item_ids, hidden.id
  end

  test "the owner still sees their provisional book" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_read)
    provisional = ::Books::Book.create!(title: "An Unapproved Import", provisional: true)
    item = list.user_list_items.create!(listable: provisional)
    sign_in_as(@user, stub_auth: true)

    get my_list_path(list)

    assert_response :success
    assert_includes @controller.view_assigns["items"].map(&:id), item.id
  end

  # --- edit / update / destroy ---

  test "edit renders for the owner" do
    sign_in_as(@user, stub_auth: true)
    get edit_my_list_path(@custom_albums)
    assert_response :success
    assert_select "#edit-list-rows"
  end

  test "edit shows a default list's name as the heading with a Built-in badge" do
    host! Rails.application.config.domains[:books]
    sign_in_as(@user, stub_auth: true)

    get edit_my_list_path(user_lists(:regular_user_books_read))
    assert_select "h1", text: /Books I've Read/
    assert_select ".badge", text: /Built-in/
    assert_select "form#delete-list-form", count: 0
  end

  test "edit shows a custom list's name as the heading, no badge, and the delete form" do
    sign_in_as(@user, stub_auth: true)
    get edit_my_list_path(@custom_albums)
    assert_select "h1", text: /My Desert Island Picks/
    assert_select ".badge", text: /Built-in/, count: 0
    assert_select "form#delete-list-form"
  end

  test "edit signed out redirects" do
    get edit_my_list_path(@custom_albums)
    assert_response :redirect
  end

  test "edit 404s for another user's list" do
    sign_in_as(users(:contractor_user), stub_auth: true)
    get edit_my_list_path(@custom_albums)
    assert_response :not_found
  end

  test "edit shows provisional books to the owner" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_read)
    provisional = ::Books::Book.create!(title: "An Unapproved Import", provisional: true)
    item = list.user_list_items.create!(listable: provisional)
    sign_in_as(@user, stub_auth: true)

    get edit_my_list_path(list)

    assert_response :success
    assert_includes @controller.view_assigns["items"].map(&:id), item.id
  end

  test "edit preloads cover images, so attachment queries do not grow with row count" do
    sign_in_as(@user, stub_auth: true)
    path = Rails.root.join("test/fixtures/files/test_image.png")
    albums = [:dark_side_of_the_moon, :wish_you_were_here, :animals, :abbey_road, :thriller].map { |name| music_albums(name) }
    albums.each do |album|
      image = Image.new(parent: album, primary: true)
      image.file.attach(io: File.open(path), filename: "cover.png", content_type: "image/png")
      image.save!
    end
    storage_queries = ->(log) { log.count { |sql| sql.include?("active_storage_attachments") || sql.include?("active_storage_blobs") } }

    albums.first(2).each { |album| @custom_albums.user_list_items.create!(listable: album) }
    two_row_log = capture_sql { get edit_my_list_path(@custom_albums) }
    assert_response :success

    albums.drop(2).each { |album| @custom_albums.user_list_items.create!(listable: album) }
    ActiveRecord::Base.connection.clear_query_cache
    five_row_log = capture_sql { get edit_my_list_path(@custom_albums) }
    assert_response :success

    assert_equal storage_queries.call(two_row_log), storage_queries.call(five_row_log)
  end

  test "show grid preloads cover images, so attachment queries do not grow with row count" do
    sign_in_as(@user, stub_auth: true)
    path = Rails.root.join("test/fixtures/files/test_image.png")
    albums = [:dark_side_of_the_moon, :wish_you_were_here, :animals, :abbey_road, :thriller].map { |name| music_albums(name) }
    albums.each do |album|
      image = Image.new(parent: album, primary: true)
      image.file.attach(io: File.open(path), filename: "cover.png", content_type: "image/png")
      image.save!
    end
    storage_queries = ->(log) { log.count { |sql| sql.include?("active_storage_attachments") || sql.include?("active_storage_blobs") } }

    albums.first(2).each { |album| @custom_albums.user_list_items.create!(listable: album) }
    two_row_log = capture_sql { get my_list_path(@custom_albums, view_mode: "grid_view") }
    assert_response :success

    albums.drop(2).each { |album| @custom_albums.user_list_items.create!(listable: album) }
    ActiveRecord::Base.connection.clear_query_cache
    five_row_log = capture_sql { get my_list_path(@custom_albums, view_mode: "grid_view") }
    assert_response :success

    assert_equal storage_queries.call(two_row_log), storage_queries.call(five_row_log)
  end

  test "edit renders a songs list" do
    sign_in_as(@user, stub_auth: true)
    get edit_my_list_path(user_lists(:regular_user_music_songs_favorites))
    assert_response :success
  end

  test "edit renders a games list" do
    host! Rails.application.config.domains[:games]
    sign_in_as(@user, stub_auth: true)
    get edit_my_list_path(user_lists(:regular_user_games_favorites))
    assert_response :success
  end

  test "edit renders a books completion list" do
    host! Rails.application.config.domains[:books]
    sign_in_as(@user, stub_auth: true)
    get edit_my_list_path(user_lists(:regular_user_books_read))
    assert_response :success
  end

  test "edit offers delete for a custom list only" do
    sign_in_as(@user, stub_auth: true)
    get edit_my_list_path(@custom_albums)
    assert_select "form[data-turbo-confirm]", 1
    get edit_my_list_path(@albums_favorites)
    assert_select "form[data-turbo-confirm]", 0
  end

  test "update refreshes the heading and the delete confirm with the new, escaped name" do
    sign_in_as(@user, stub_auth: true)
    patch my_list_path(@custom_albums), params: {user_list: {name: "Fish & <i>Chips</i>"}}, as: :turbo_stream
    assert_response :success

    assert_select "turbo-stream[action=update][target=list-name-heading] template", text: "Fish & <i>Chips</i>"
    assert_select "turbo-stream[action=update][target=list-name-heading] template i", count: 0
    assert_select "turbo-stream[action=replace][target=delete-list-form] template form#delete-list-form[data-turbo-confirm*=?]", "Fish & <i>Chips</i>"
  end

  test "update renames a custom list" do
    sign_in_as(@user, stub_auth: true)
    patch my_list_path(@custom_albums), params: {user_list: {name: "  Island Picks  ", description: "", public: "0"}}, as: :turbo_stream
    assert_response :success
    assert_equal "text/vnd.turbo-stream.html", response.media_type
    @custom_albums.reload
    assert_equal "Island Picks", @custom_albums.name
    assert_nil @custom_albums.description
    refute @custom_albums.public?
  end

  test "update with a blank name answers 422 as a turbo stream and keeps the name" do
    sign_in_as(@user, stub_auth: true)
    patch my_list_path(@custom_albums), params: {user_list: {name: "  "}}, as: :turbo_stream
    assert_response :unprocessable_entity
    assert_equal "text/vnd.turbo-stream.html", response.media_type
    assert_includes response.body, "list-details-errors"
    assert_equal "My Desert Island Picks", @custom_albums.reload.name
  end

  test "update with an over-long description answers 422" do
    sign_in_as(@user, stub_auth: true)
    patch my_list_path(@custom_albums), params: {user_list: {description: "x" * 1001}}, as: :turbo_stream
    assert_response :unprocessable_entity
    assert_equal "Albums I'd take to a desert island", @custom_albums.reload.description
  end

  test "update refuses to rename a default list" do
    sign_in_as(@user, stub_auth: true)
    patch my_list_path(@albums_favorites), params: {user_list: {name: "Renamed"}}, as: :turbo_stream
    assert_response :unprocessable_entity
    assert_equal "text/vnd.turbo-stream.html", response.media_type
    assert_equal "Favorite Albums", @albums_favorites.reload.name
  end

  test "update saves a default list's description" do
    sign_in_as(@user, stub_auth: true)
    patch my_list_path(@albums_favorites), params: {user_list: {description: "My best"}}, as: :turbo_stream
    assert_response :success
    assert_equal "My best", @albums_favorites.reload.description
  end

  test "update 404s as a turbo stream for another user's list" do
    sign_in_as(users(:contractor_user), stub_auth: true)
    patch my_list_path(@custom_albums), params: {user_list: {name: "Mine now"}}, as: :turbo_stream
    assert_response :not_found
    assert_equal "text/vnd.turbo-stream.html", response.media_type
    assert_equal "My Desert Island Picks", @custom_albums.reload.name
  end

  test "update signed out answers 401 as a turbo stream" do
    patch my_list_path(@custom_albums), params: {user_list: {name: "X"}}, as: :turbo_stream
    assert_response :unauthorized
    assert_equal "text/vnd.turbo-stream.html", response.media_type
  end

  test "update with an invalid CSRF token answers 422 as a turbo stream" do
    sign_in_as(@user, stub_auth: true)
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    patch my_list_path(@custom_albums), params: {authenticity_token: "bogus", user_list: {name: "X"}}, as: :turbo_stream
    assert_response :unprocessable_entity
    assert_equal "text/vnd.turbo-stream.html", response.media_type
  ensure
    ActionController::Base.allow_forgery_protection = original
  end

  test "destroy deletes a custom list and redirects to the dashboard" do
    sign_in_as(@user, stub_auth: true)
    assert_difference -> { UserList.count }, -1 do
      delete my_list_path(@custom_albums)
    end
    assert_response :see_other
    assert_redirected_to my_lists_path
  end

  # The dashboard is uncached and owner-only, so the flash survives the
  # redirect; the page turns it into a toast with an inline turbo-stream.
  test "destroy confirms on the dashboard with an escaped toast naming the list" do
    sign_in_as(@user, stub_auth: true)
    @custom_albums.update!(name: "Fish & <i>Chips</i>")

    delete my_list_path(@custom_albums)
    follow_redirect!

    assert_response :success
    assert_select "turbo-stream[action=append][target=toast-region] template", count: 1 do |template|
      html = template.first.inner_html
      assert_includes html, "Deleted “Fish &amp; &lt;i&gt;Chips&lt;/i&gt;”"
      assert_not_includes html, "<i>Chips</i>"
    end

    get my_lists_path
    assert_select "turbo-stream[target=toast-region]", count: 0
  end

  test "destroy refuses a default list with 422 and keeps it" do
    sign_in_as(@user, stub_auth: true)
    assert_no_difference -> { UserList.count } do
      delete my_list_path(@albums_favorites), as: :turbo_stream
    end
    assert_response :unprocessable_entity
    assert_equal "text/vnd.turbo-stream.html", response.media_type
  end

  test "destroy 404s as a turbo stream for another user's list" do
    sign_in_as(users(:contractor_user), stub_auth: true)
    assert_no_difference -> { UserList.count } do
      delete my_list_path(@custom_albums), as: :turbo_stream
    end
    assert_response :not_found
    assert_equal "text/vnd.turbo-stream.html", response.media_type
  end

  test "show renders the Edit list link for the owner only" do
    sign_in_as(@user, stub_auth: true)
    get my_list_path(@custom_albums)
    assert_select "a[href=?]", edit_my_list_path(@custom_albums)

    sign_in_as(users(:contractor_user), stub_auth: true)
    get my_list_path(@custom_albums)
    assert_response :success
    assert_select "a[href=?]", edit_my_list_path(@custom_albums), 0
  end

  # --- legacy /user_lists redirects ---

  test "legacy /user_lists index 301s to /my/lists" do
    host! Rails.application.config.domains[:books]
    get "/user_lists"
    assert_response :moved_permanently
    assert_redirected_to "/my/lists"
  end

  test "legacy /user_lists/new 301s to /my/lists and is not read as an id" do
    host! Rails.application.config.domains[:books]
    get "/user_lists/new"
    assert_response :moved_permanently
    assert_redirected_to "/my/lists"
  end

  test "legacy /user_lists/:id/edit 301s to the edit page" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_favorites)
    get "/user_lists/#{list.id}/edit"
    assert_response :moved_permanently
    assert_redirected_to "/my/lists/#{list.id}/edit"
  end

  test "the /user_lists/:id alias still resolves to the show action" do
    host! Rails.application.config.domains[:books]
    sign_in_as(@user, stub_auth: true)
    get "/user_lists/#{user_lists(:regular_user_books_favorites).id}"
    assert_response :success
  end

  # --- Turbo frame integrity ---
  #
  # Every link inside the list_items frame has to break out of it: the book,
  # album, game and song show pages have no list_items frame, so a link scoped
  # to the frame renders "Content missing". See CLAUDE.md, "Turbo Frames trap
  # links".

  test "no link in an albums list is trapped in the list_items frame" do
    sign_in_as(@user, stub_auth: true)

    %w[table_view grid_view].each do |mode|
      assert_no_frame_trapped_links my_list_path(@albums_favorites, view_mode: mode)
    end
  end

  test "no link in a songs list is trapped in the list_items frame" do
    sign_in_as(@user, stub_auth: true)

    %w[table_view grid_view].each do |mode|
      assert_no_frame_trapped_links my_list_path(
        user_lists(:regular_user_music_songs_favorites), view_mode: mode
      )
    end
  end

  test "no link in a books list is trapped in the list_items frame" do
    host! Rails.application.config.domains[:books]
    sign_in_as(@user, stub_auth: true)

    %w[table_view grid_view].each do |mode|
      assert_no_frame_trapped_links my_list_path(
        user_lists(:regular_user_books_favorites), view_mode: mode
      )
    end
  end

  test "no link in a games list is trapped in the list_items frame" do
    host! Rails.application.config.domains[:games]
    sign_in_as(@user, stub_auth: true)

    %w[table_view grid_view].each do |mode|
      assert_no_frame_trapped_links my_list_path(
        user_lists(:regular_user_games_favorites), view_mode: mode
      )
    end
  end

  test "pagination stays inside the list_items frame" do
    seed_list_items(@albums_favorites, 100)
    sign_in_as(@user, stub_auth: true)

    get my_list_path(@albums_favorites)

    assert_response :success
    assert_select %(turbo-frame#list_items a[data-turbo-frame="list_items"]), minimum: 1
  end

  test "no link on a paginated list is trapped in the list_items frame" do
    seed_list_items(@albums_favorites, 100)
    sign_in_as(@user, stub_auth: true)

    assert_no_frame_trapped_links my_list_path(@albums_favorites)
  end

  # --- create ---

  test "create makes a custom album list and redirects to it" do
    sign_in_as(@user, stub_auth: true)
    assert_difference -> { @user.user_lists.count }, 1 do
      post my_lists_path, params: {user_list: {name: "  Road Trip ", description: "Loud", public: "1", type: "Music::Albums::UserList"}}
    end
    list = @user.user_lists.order(:id).last
    assert_redirected_to my_list_path(list)
    assert_response :see_other
    assert_equal ["Road Trip", "Loud", true, "custom"], [list.name, list.description, list.public, list.list_type]
    assert_instance_of Music::Albums::UserList, list
  end

  test "create on music requires a valid type" do
    sign_in_as(@user, stub_auth: true)
    assert_no_difference -> { UserList.count } do
      post my_lists_path, params: {user_list: {name: "X", type: "Games::UserList"}}
    end
    assert_response :unprocessable_entity
    assert_equal "text/vnd.turbo-stream.html", response.media_type
  end

  test "create with a blank name answers 422 as a turbo stream and creates nothing" do
    sign_in_as(@user, stub_auth: true)
    assert_no_difference -> { UserList.count } do
      post my_lists_path, params: {user_list: {name: "  ", type: "Music::Albums::UserList"}}
    end
    assert_response :unprocessable_entity
    assert_equal "text/vnd.turbo-stream.html", response.media_type
    assert_includes response.body, "new-list-errors"
  end

  test "create signed out answers 401 as a turbo stream" do
    post my_lists_path, params: {user_list: {name: "X", type: "Music::Albums::UserList"}}, as: :turbo_stream
    assert_response :unauthorized
    assert_equal "text/vnd.turbo-stream.html", response.media_type
  end

  test "create with an invalid CSRF token answers 422 as a turbo stream" do
    sign_in_as(@user, stub_auth: true)
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    post my_lists_path, params: {authenticity_token: "bogus", user_list: {name: "X", type: "Music::Albums::UserList"}}, as: :turbo_stream
    assert_response :unprocessable_entity
    assert_equal "text/vnd.turbo-stream.html", response.media_type
  ensure
    ActionController::Base.allow_forgery_protection = original
  end

  test "dashboard shows the rankings line on the favorites card only" do
    host! Rails.application.config.domains[:books]
    sign_in_as(@user, stub_auth: true)
    get my_lists_path
    assert_response :success
    assert_equal 1, response.body.scan("Counts toward the site rankings").size
  end

  test "a Pundit denial on a non-stream action keeps the HTML redirect" do
    sign_in_as(@user, stub_auth: true)
    UserListPolicy.any_instance.stubs(:show?).returns(false)
    get my_list_path(@albums_favorites)
    assert_response :redirect
  end

  test "dashboard offers the new list dialog" do
    sign_in_as(@user, stub_auth: true)
    get my_lists_path
    assert_select "dialog#new-list-dialog"
    assert_select "dialog#new-list-dialog [maxlength='100'][name='user_list[name]']"
  end

  # --- add a missing book (books lists, owner only) ---

  test "the owner of a books list gets the add-a-book dialog, the strip frame and the dropdown footer" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_favorites)
    sign_in_as(@user, stub_auth: true)

    get my_list_path(list)

    assert_response :success
    assert_select "dialog[data-testid=book-submission-dialog]", count: 1
    assert_select "[data-testid=book-submission-strip] turbo-frame#book_submissions[src='#{books_my_list_book_submissions_path(list)}'][target=_top]", count: 1
    assert_select "[data-autocomplete-footer-testid-value=add-missing-book]", count: 1
  end

  test "nothing is mounted for a viewer who is not the owner" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_favorites)
    list.update!(public: true)
    sign_in_as(users(:admin_user), stub_auth: true)

    get my_list_path(list)

    assert_response :success
    assert_select "dialog[data-testid=book-submission-dialog]", count: 0
    assert_select "turbo-frame#book_submissions", count: 0
    assert_select "[data-autocomplete-footer-testid-value]", count: 0
  end

  test "nothing is mounted for an anonymous viewer of a public books list" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_favorites)
    list.update!(public: true)

    get my_list_path(list)

    assert_response :success
    assert_select "dialog[data-testid=book-submission-dialog]", count: 0
    assert_select "turbo-frame#book_submissions", count: 0
  end

  test "nothing is mounted on a music list" do
    sign_in_as(@user, stub_auth: true)

    get my_list_path(@albums_favorites)

    assert_response :success
    assert_select "dialog[data-testid=book-submission-dialog]", count: 0
    assert_select "turbo-frame#book_submissions", count: 0
    assert_select "[data-autocomplete-footer-label-value]", count: 0
  end

  test "the owner sees Not yet reviewed on a provisional book, in both layouts" do
    host! Rails.application.config.domains[:books]
    list = user_lists(:regular_user_books_favorites)
    books_books(:war_and_peace).update_columns(provisional: true)
    sign_in_as(@user, stub_auth: true)

    %w[table_view grid_view].each do |mode|
      get my_list_path(list, view_mode: mode)
      assert_select "[data-testid=not-yet-reviewed]", count: 1
    end
  end

  private

  # Bulk-inserts filler albums + list items so pagination tests can reach page
  # 2+ against the controller's limit of 100, mirroring the books ranked_items
  # helper. insert_all skips callbacks deliberately (avoids search indexing).
  def seed_list_items(list, count)
    now = Time.current
    rows = Array.new(count) do |i|
      {title: "Filler Album #{i}", slug: "filler-album-#{list.id}-#{i}", created_at: now, updated_at: now}
    end
    ids = Music::Album.insert_all(rows, returning: :id).rows.flatten

    start_position = list.user_list_items.maximum(:position).to_i + 1
    UserListItem.insert_all(
      ids.each_with_index.map do |id, i|
        {user_list_id: list.id, listable_id: id, listable_type: "Music::Album",
         position: start_position + i, created_at: now, updated_at: now}
      end
    )
  end

  def reading_books_list
    list = Books::UserList.create!(
      user: @user,
      name: "Books I'm Reading",
      list_type: :reading
    )
    list.user_list_items.create!(listable: books_books(:war_and_peace))
    list
  end

  def capture_sql
    queries = []
    callback = ->(_n, _s, _f, _i, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
    queries
  end

  # Distinct listable ids in render order (rows/cards carry data-listable-id),
  # filtered to the items actually in this list.
  def rendered_listable_ids(list)
    target = list.user_list_items.pluck(:listable_id)
    response.body.scan(/data-listable-id="(\d+)"/).flatten.map(&:to_i)
      .uniq.select { |id| target.include?(id) }
  end
end
