require "test_helper"

module Books
  class YearRankingsControllerTest < ActionDispatch::IntegrationTest
    setup do
      host! "dev-new.thegreatestbooks.org"
      @year = ranking_configurations(:books_year_2025)
      make_year_ranking_public(@year)
    end

    test "index links only the public year rankings" do
      get "/rankings/years"

      assert_response :success
      assert_select "a[href='/rankings/years/2025']"
      assert_select "a[href='/rankings/years/2024']", count: 0
      assert_equal true, @controller.view_assigns["indexable"]
      assert_equal "/rankings/years", @controller.view_assigns["canonical_path"]
    end

    test "index with no public years still renders" do
      Books::RankingConfiguration.stubs(:public_year_rankings).returns(Books::RankingConfiguration.none)

      get "/rankings/years"

      assert_response :success
      assert_select "a[href^='/rankings/years/']", count: 0
      assert_equal false, @controller.view_assigns["indexable"]
    end

    test "show renders a public year, indexable with its own canonical" do
      get "/rankings/years/2025"

      assert_response :success
      assert_equal true, @controller.view_assigns["indexable"]
      assert_equal "/rankings/years/2025", @controller.view_assigns["canonical_path"]
      assert_select "link[rel=canonical][href$='/rankings/years/2025']"
    end

    test "show 404s for a year ranking with no lists or books" do
      get "/rankings/years/1965"

      assert_response :not_found
    end

    test "show 404s for an existing year ranking that is not public" do
      RankedItem.where(ranking_configuration_id: @year.id).delete_all

      get "/rankings/years/2025"

      assert_response :not_found
    end

    test "page 2 is out of range when the year has fewer than 101 books" do
      get "/rankings/years/2025/page/2"

      assert_response :not_found
    end

    test "page 2 renders when the year has more than 100 ranked books" do
      101.times do |i|
        book = Books::Book.create!(title: "Year filler #{i}")
        RankedItem.create!(ranking_configuration: @year, item: book, rank: i + 1)
      end

      get "/rankings/years/2025/page/2"

      assert_response :success
      assert_equal "/rankings/years/2025/page/2", @controller.view_assigns["canonical_path"]
    end

    test "the year route does not shadow the rankings page" do
      get "/rankings"

      assert_response :success
    end
  end
end
