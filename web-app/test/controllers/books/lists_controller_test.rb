require "test_helper"

module Books
  class ListsControllerTest < ActionDispatch::IntegrationTest
    setup do
      host! "dev-new.thegreatestbooks.org"
      @rc = ranking_configurations(:books_global)
      @list = Books::List.create!(name: "Guardian 100", source: "The Guardian", status: :active)
      @ranked_list = RankedList.create!(list: @list, ranking_configuration: @rc, weight: 80)
    end

    test "index renders" do
      get "/lists"
      assert_response :success
    end

    test "index is indexable and cacheable by default" do
      get "/lists"

      assert @controller.view_assigns["indexable"]
      assert_match(/public/, response.headers["Cache-Control"])
    end

    test "index accepts the newest sort" do
      get "/lists?sort=newest"

      assert_response :success
      assert_equal "newest", @controller.view_assigns["sort"]
    end

    test "index falls back to weight for an unknown sort" do
      get "/lists?sort=bogus"

      assert_response :success
      assert_equal "weight", @controller.view_assigns["sort"]
    end

    test "search suppresses indexing and edge caching" do
      get "/lists?q=guardian"

      assert_response :success
      assert_not @controller.view_assigns["indexable"]
      assert_match(/no-store/, response.headers["Cache-Control"])
    end

    test "path-based pagination resolves the page" do
      seed_lists(60)

      get "/lists/page/2"

      assert_response :success
      assert_equal 2, @controller.view_assigns["pagy"].page
    end

    test "404s past the last page" do
      get "/lists/page/99"
      assert_response :not_found
    end

    test "renders an explicit ranking configuration" do
      get "/rc/#{@rc.id}/lists"
      assert_response :success
    end

    test "item counts are loaded for the page" do
      ListItem.create!(list: @list, listable: books_books(:war_and_peace), position: 1)

      get "/lists"

      assert_equal 1, @controller.view_assigns["item_counts"][@list.id]
    end

    test "index issues a bounded number of queries regardless of list count" do
      seed_lists(40)

      get "/lists"
      assert_response :success

      ActiveRecord::Base.connection.clear_query_cache
      assert_queries_count(4) { get "/lists" }
    end

    test "show renders an active list" do
      get "/lists/#{@list.id}"
      assert_response :success
    end

    # Presentation of the who-voted section is covered by
    # e2e/tests/books/admin/lists.spec.ts; this pins that the page renders.
    test "show renders with a short and a long voter_details" do
      ["Jane Doe, critic\nJohn Roe, editor", "Jane Doe, critic. " * 40].each do |text|
        @list.update!(voter_details: text)
        get "/lists/#{@list.id}"
        assert_response :success
      end
    end

    test "show 404s for a non-active list" do
      @list.update!(status: :unapproved)

      get "/lists/#{@list.id}"

      assert_response :not_found
    end

    test "show 404s for an unknown id" do
      get "/lists/999999"
      assert_response :not_found
    end

    test "show is indexable when the list is in the ranking configuration" do
      get "/lists/#{@list.id}"

      assert @controller.view_assigns["indexable"]
    end

    test "show is not indexable when the list is outside the ranking configuration" do
      @ranked_list.destroy!

      get "/lists/#{@list.id}"

      assert_response :success
      assert_not @controller.view_assigns["indexable"]
    end

    test "show paginates its items" do
      seed_items(120)

      get "/lists/#{@list.id}/page/2"

      assert_response :success
      assert_equal 2, @controller.view_assigns["pagy"].page
    end

    test "show 404s past the last item page" do
      get "/lists/#{@list.id}/page/99"
      assert_response :not_found
    end

    test "show ranks a book by its position on the list, not its global rank" do
      book = books_books(:war_and_peace)
      ListItem.create!(list: @list, listable: book, position: 3)
      RankedItem.create!(item: book, ranking_configuration: @rc, rank: 7, score: 50)

      get "/lists/#{@list.id}"

      card = css_select("[data-listable-id='#{book.id}']").first
      assert_match(/Rank\s*#3/, card.text)
      assert_no_match(/Rank\s*#7/, card.text)
    end

    test "show omits the rank when the list item has no position" do
      book = books_books(:war_and_peace)
      ListItem.create!(list: @list, listable: book, position: nil)
      RankedItem.create!(item: book, ranking_configuration: @rc, rank: 7, score: 50)

      get "/lists/#{@list.id}"

      card = css_select("[data-listable-id='#{book.id}']").first
      assert_no_match(/Rank\s*#/, card.text)
    end

    test "show survives a list item whose listable no longer exists" do
      ListItem.create!(list: @list, listable_type: "Books::Book", listable_id: 999_999_999, position: 1)

      get "/lists/#{@list.id}"

      assert_response :success
    end

    test "show issues a bounded number of queries and preloads covers" do
      book = books_books(:war_and_peace)
      ListItem.create!(list: @list, listable: book, position: 1)
      seed_items(20)

      covered_books = [book] + Books::Book.where(title: (0...5).map { |i| "Item Book #{i}" }).to_a
      covered_books.each do |covered_book|
        image = Image.new(parent: covered_book, primary: true)
        image.file.attach(io: StringIO.new("fake image data"), filename: "cover.jpg", content_type: "image/jpeg")
        image.save!
      end

      get "/lists/#{@list.id}"
      assert_response :success

      ActiveRecord::Base.connection.clear_query_cache
      assert_queries_count(13) { get "/lists/#{@list.id}" }
    end

    test "legacy sorted-by weight redirects to the canonical index" do
      get "/lists/sorted-by/weight"
      assert_redirected_to "/lists"
      assert_response :moved_permanently
    end

    test "legacy sorted-by created_at redirects to the newest sort" do
      get "/lists/sorted-by/created_at"
      assert_redirected_to "/lists?sort=newest"
      assert_response :moved_permanently
    end

    test "legacy paged sorted-by redirects to the canonical index" do
      get "/lists/sorted-by/weight/page/3"
      assert_redirected_to "/lists"
      assert_response :moved_permanently
    end

    test "legacy collection pages redirect to the canonical index" do
      ["/lists/search_results", "/lists/condensed", "/lists/help",
        "/lists/pending_lists", "/lists/specialized_edit"].each do |path|
        get path
        assert_redirected_to "/lists"
        assert_response :moved_permanently
      end
    end

    test "legacy view-prefixed list detail redirects to the plain path" do
      get "/v/grid/lists/#{@list.id}"
      assert_redirected_to "/lists/#{@list.id}"
      assert_response :moved_permanently
    end

    test "legacy view-prefixed index redirects to the canonical index" do
      get "/v/table/lists"
      assert_redirected_to "/lists"
      assert_response :moved_permanently
    end

    test "a nested q param does not blow up" do
      get "/lists?q[a]=1"

      assert_response :success
      assert_nil @controller.view_assigns["query"]
    end

    test "an array q param does not blow up" do
      get "/lists?q[]=a"

      assert_response :success
      assert_nil @controller.view_assigns["query"]
    end

    test "a 404 is not edge-cacheable" do
      get "/lists/999999"

      assert_response :not_found
      assert_match(/no-store/, response.headers["Cache-Control"])
    end

    test "page one of the index redirects to the canonical path" do
      get "/lists/page/1"
      assert_redirected_to "/lists"
      assert_response :moved_permanently
    end

    test "page one of a list redirects to the canonical path" do
      get "/lists/#{@list.id}/page/1"
      assert_redirected_to "/lists/#{@list.id}"
      assert_response :moved_permanently
    end

    test "page one of an rc-scoped index redirects to the canonical path" do
      get "/rc/#{@rc.id}/lists/page/1"
      assert_redirected_to "/lists"
      assert_response :moved_permanently
    end

    test "rc-scoped index keeps the rc segment in its own controls" do
      get "/rc/#{@rc.id}/lists"

      assert_response :success
      assert_select "a[href=?]", "/rc/#{@rc.id}/lists/#{@list.id}"
      assert_select "form[action=?]", "/rc/#{@rc.id}/lists"
    end

    test "index links to the submission form" do
      get "/lists"

      assert_response :success
      assert_select "a[href=?]", "/lists/new"
    end

    test "the lists index for a shared user-owned configuration is never cached" do
      config = ranking_configurations(:books_user_shared)

      get "/rc/#{config.id}/lists"

      assert_response :success
      assert_match "no-store", response.headers["Cache-Control"].to_s
    end

    test "the lists index for a private user-owned configuration 404s for a non-owner" do
      get "/rc/#{ranking_configurations(:books_user).id}/lists"
      assert_response :not_found
    end

    test "a list page under a shared user-owned configuration is never cached" do
      config = ranking_configurations(:books_user_shared)
      list = Books::List.create!(name: "Shared config list", source: "Test", status: :active)
      RankedList.create!(list: list, ranking_configuration: config, weight: 50)

      get "/rc/#{config.id}/lists/#{list.id}"

      assert_response :success
      assert_match "no-store", response.headers["Cache-Control"].to_s
    end

    private

    def seed_lists(count)
      count.times do |i|
        list = Books::List.create!(name: "Filler #{i}", status: :active)
        RankedList.create!(list: list, ranking_configuration: @rc, weight: i)
      end
    end

    def seed_items(count)
      now = Time.current
      rows = Array.new(count) { |i| {title: "Item Book #{i}", slug: "item-book-#{i}", created_at: now, updated_at: now} }
      ids = Books::Book.insert_all(rows, returning: :id).rows.flatten
      ListItem.insert_all(
        ids.each_with_index.map do |id, i|
          {list_id: @list.id, listable_id: id, listable_type: "Books::Book",
           position: i + 1, created_at: now, updated_at: now}
        end
      )
    end

    test "users-favorites redirects to the generated favorites list" do
      favorites = Books::List.create!(name: "Our Users' Favorite Books of All Time", status: :active,
        auto_generated_kind: :user_favorites)

      get "/lists/users-favorites"

      assert_redirected_to "/lists/#{favorites.id}"
      assert_response :found
    end

    test "users-favorites is a 404 when the generated list does not exist yet" do
      get "/lists/users-favorites"

      assert_response :not_found
    end

    # The legacy site's three hand-maintained favorites lists (268, 463, 464)
    # are never migrated -- the generated list supersedes them -- so their
    # old URLs would otherwise 404 for anyone holding a bookmark or a search
    # result.
    test "the superseded legacy favorites list ids redirect permanently to the generated list" do
      favorites = Books::List.create!(name: "Our Users' Favorite Books of All Time", status: :active,
        auto_generated_kind: :user_favorites)

      %w[268 463 464].each do |legacy_id|
        get "/lists/#{legacy_id}"

        assert_redirected_to "/lists/#{favorites.id}"
        assert_response :moved_permanently
      end
    end

    test "other list ids still reach the list page" do
      get "/lists/#{@list.id}"

      assert_response :success
    end

    def year_list_on_public_2025
      year = ranking_configurations(:books_year_2025)
      make_year_ranking_public(year)
      list = Books::List.create!(name: "Best of 2025", status: :active, covered_year: 2025)
      [list, RankedList.create!(list: list, ranking_configuration: year, weight: 41)]
    end

    test "year-end index lists year lists and is indexable and cacheable" do
      list, _ = year_list_on_public_2025

      get "/lists/year-end"

      assert_response :success
      assert @controller.view_assigns["indexable"]
      assert_match(/public/, response.headers["Cache-Control"])
      assert_includes @controller.view_assigns["ranked_lists"].map(&:list_id), list.id
    end

    test "an empty year-end index is not indexable" do
      get "/lists/year-end"

      assert_response :success
      assert_not @controller.view_assigns["indexable"]
    end

    test "year-end index with a query is not indexable or cached" do
      get "/lists/year-end", params: {q: "best"}

      assert_response :success
      assert_not @controller.view_assigns["indexable"]
      assert_no_match(/public/, response.headers["Cache-Control"].to_s)
    end

    test "year-end index does not list main ranking lists, and the main index does not list year lists" do
      list, _ = year_list_on_public_2025

      get "/lists/year-end"
      assert_not_includes @controller.view_assigns["ranked_lists"].map(&:list_id), @list.id

      get "/lists"
      main_ids = @controller.view_assigns["ranked_lists"].map(&:list_id)
      assert_not_includes main_ids, list.id
      assert_includes main_ids, @list.id
    end

    test "year-end paging past the last page is a 404" do
      get "/lists/year-end/page/9"

      assert_response :not_found
    end

    test "a year list page is indexable and uses its year ranking row" do
      list, ranked = year_list_on_public_2025

      get "/lists/#{list.id}"

      assert_response :success
      assert @controller.view_assigns["indexable"]
      assert_equal ranked, @controller.view_assigns["ranked_list"]
      assert_equal ranked.ranking_configuration, @controller.view_assigns["year_ranking"]
    end

    test "a list on no ranking is not indexable" do
      loose = Books::List.create!(name: "Loose", status: :active)

      get "/lists/#{loose.id}"

      assert_response :success
      assert_not @controller.view_assigns["indexable"]
      assert_nil @controller.view_assigns["year_ranking"]
    end
  end
end
