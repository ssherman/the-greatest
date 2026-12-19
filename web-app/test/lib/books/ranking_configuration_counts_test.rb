require "test_helper"

module Books
  class RankingConfigurationCountsTest < ActiveSupport::TestCase
    test "returns an empty hash for no ids" do
      assert_equal({}, RankingConfigurationCounts.call([]))
    end

    test "counts ranked books and active lists per configuration" do
      primary = ranking_configurations(:books_global)
      year = ranking_configurations(:books_year_2025)
      RankedItem.create!(item: books_books(:war_and_peace), ranking_configuration: primary, rank: 1, score: 100)
      RankedItem.create!(item: books_books(:crime_and_punishment), ranking_configuration: primary, rank: 2, score: 90)
      RankedItem.create!(item: books_books(:got), ranking_configuration: primary, rank: nil, score: 0)
      lists(:books_list).update!(status: :active)
      RankedList.create!(list: lists(:approved_list), ranking_configuration: primary, weight: 5)

      counts = RankingConfigurationCounts.call([primary.id, year.id])

      assert_equal({item_count: 2, list_count: 1}, counts.fetch(primary.id))
      assert_equal({item_count: 0, list_count: 0}, counts.fetch(year.id))
    end
  end
end
