require "test_helper"

module Books
  # Which pages carry the ad marker is decided per controller with
  # `ads_eligible`. Both lists matter: a missing marker loses revenue, a stray
  # one puts ads on a members or account page.
  class AdEligibilityTest < ActionDispatch::IntegrationTest
    setup do
      host! "dev-new.thegreatestbooks.org"
      cookies["tg_ads_dev"] = "1"
    end

    test "public browsing pages carry the ad marker" do
      book = books_books(:war_and_peace)
      author = books_authors(:tolstoy)
      list = Books::List.create!(name: "Guardian 100", source: "The Guardian", status: :active)
      RankedList.create!(list: list, ranking_configuration: ranking_configurations(:books_global), weight: 80)
      favorites = Books::List.create!(name: "Our Users' Favorite Books of All Time", status: :active,
        auto_generated_kind: :user_favorites)
      saved_search = saved_searches(:books_public)
      # The saved-search and search query layers are covered elsewhere; this is
      # about the marker.
      ::Search::Books::Search::BookAdvanced.stubs(:call)
        .returns({ids: [book.id], total: 1, total_relation: "eq"})
      ::Search::Books::Search::BookGeneral.stubs(:call)
        .returns([{id: book.id.to_s, score: 10.0, source: {"title" => book.title}}])

      paths = [
        "/", "/rankings", "/categories", "/countries", "/lists", "/lists/#{list.id}", "/lists/users-favorites",
        "/book/#{book.slug}", "/book/#{book.slug}/similar", "/author/#{author.slug}",
        "/author/#{author.slug}/all-books", "/authors", "/global-canon", "/rankings/archive",
        "/search?q=war", "/searches/#{saved_search.id}", "/news"
      ]
      paths << "/news/#{news_posts(:books_december_update).slug}"
      assert_equal favorites.id, List.find_by(auto_generated_kind: :user_favorites).id

      paths.each do |path|
        get path
        follow_redirect! while response.redirect?
        assert_response :success, path
        assert_select "body[data-tg-ads-page=?]", "1", {}, "expected the ad marker on #{path}"
      end
    end

    test "task and membership pages never carry the ad marker" do
      public_list = user_lists(:regular_user_books_favorites)
      public_list.update!(public: true)
      goal = books_reading_goals(:public_goal_other_user)
      profile = books_profiles(:public_profile)

      [
        "/membership", "/privacy_policy", "/deletion_policy", "/developers", "/lists/new",
        "/user_lists/#{public_list.id}", "/reading_goals/#{goal.id}", "/profiles/#{profile.id}"
      ].each { |path| assert_no_ad_marker path }

      sign_in_as(users(:regular_user), stub_auth: true)
      # /membership/thanks re-reads Stripe for a user with a customer id.
      Services::Billing::ReconcileCustomer.stubs(:call)
      ["/members", "/membership/thanks", "/my/profile", "/my/password", "/my/reading-goals", "/my/goodreads-import",
        "/recommendations"].each { |path| assert_no_ad_marker path }
    end

    # AdSense forbids ads on a screen without publisher content: the bare search
    # box and "No results found" are both that.
    test "a search with no query or no results never carries the ad marker" do
      ::Search::Books::Search::BookGeneral.stubs(:call).returns([])

      ["/search", "/search?q=", "/search?q=zzzznothing"].each { |path| assert_no_ad_marker path }
    end

    # Spec section 1 lists public saved searches only. The owner can open a
    # private one at the same route.
    test "a private saved search never carries the ad marker, even for its owner" do
      ::Search::Books::Search::BookAdvanced.stubs(:call)
        .returns({ids: [books_books(:war_and_peace).id], total: 1, total_relation: "eq"})
      sign_in_as(users(:regular_user), stub_auth: true)

      assert_no_ad_marker "/searches/#{saved_searches(:books_private).id}"
      assert_response :success
    end

    test "missing records on eligible actions are 404s without the ad marker" do
      ["/book/no-such-slug", "/author/no-such-slug", "/lists/999999999", "/news/no-such-slug"].each do |path|
        get path
        assert_response :not_found, path
        assert_select "body[data-tg-ads-page]", {count: 0}, "unexpected ad marker on #{path}"
      end
    end

    private

    def assert_no_ad_marker(path)
      get path
      follow_redirect! while response.redirect?
      assert_select "body[data-tg-ads-page]", {count: 0}, "unexpected ad marker on #{path}"
      assert_select "body"
    end
  end
end
