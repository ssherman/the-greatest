require "test_helper"

module Books
  class YearListsQueryTest < ActiveSupport::TestCase
    setup do
      @year_2025 = ranking_configurations(:books_year_2025)
      make_year_ranking_public(@year_2025)
      @year_list = Books::List.create!(name: "Best of 2025", status: :active, covered_year: 2025)
      RankedList.create!(list: @year_list, ranking_configuration: @year_2025, weight: 40)
    end

    def lists = YearListsQuery.call.map(&:list)

    test "returns a list on a public year ranking" do
      assert_includes lists, @year_list
    end

    test "excludes a list on a year ranking that is still empty" do
      empty = Books::RankingConfiguration.create!(name: "The Best Books of 2024", global: true, primary: false,
        archived: false, algorithm_version: 1, exponent: 3.0, bonus_pool_percentage: 6.0, min_list_weight: 1, year: 2024)
      list = Books::List.create!(name: "Best of 2024", status: :active)
      RankedList.create!(list: list, ranking_configuration: empty, weight: 10)

      assert_not_includes lists, list
    end

    test "excludes an unapproved list" do
      @year_list.update!(status: :approved)

      assert_not_includes lists, @year_list
    end

    test "excludes lists on the main ranking" do
      main = Books::List.create!(name: "Main only", status: :active)
      RankedList.create!(list: main, ranking_configuration: ranking_configurations(:books_global), weight: 90)

      assert_not_includes lists, main
    end

    test "orders newer years first, then heavier weights" do
      year_2024 = Books::RankingConfiguration.create!(name: "The Best Books of 2024", global: true, primary: false,
        archived: false, algorithm_version: 1, exponent: 3.0, bonus_pool_percentage: 6.0, min_list_weight: 1, year: 2024)
      make_year_ranking_public(year_2024)
      older = Books::List.create!(name: "Best of 2024", status: :active)
      RankedList.create!(list: older, ranking_configuration: year_2024, weight: 99)
      heavier = Books::List.create!(name: "Heavier 2025", status: :active)
      RankedList.create!(list: heavier, ranking_configuration: @year_2025, weight: 60)

      ordered = lists
      assert_equal [heavier, @year_list], ordered.first(2)
      assert_operator ordered.index(@year_list), :<, ordered.index(older)
    end

    test "query filters by list text" do
      other = Books::List.create!(name: "Zzyzx roundup", status: :active)
      RankedList.create!(list: other, ranking_configuration: @year_2025, weight: 5)

      assert_equal [other], YearListsQuery.call(query: "Zzyzx").map(&:list)
    end
  end
end
