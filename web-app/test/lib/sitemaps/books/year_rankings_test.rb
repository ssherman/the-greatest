require "test_helper"

module Sitemaps
  module Books
    class YearRankingsTest < ActiveSupport::TestCase
      setup do
        @year = ranking_configurations(:books_year_2025)
        make_year_ranking_public(@year)
      end

      def paths_in(offset:, limit:) = Sitemaps::Books::YearRankings.new.entries(offset: offset, limit: limit).map(&:path)

      def paths(source) = source.entries(offset: 0, limit: 10_000).map(&:path)

      test "key is year_rankings" do
        assert_equal "year_rankings", Sitemaps::Books::YearRankings.new.key
      end

      test "lists public years only" do
        source = Sitemaps::Books::YearRankings.new

        assert_equal ["/rankings/years/2025", "/rankings/years/2025/lists"], paths(source)
        assert_equal 2, source.count
      end

      test "is empty when no year is public" do
        RankedItem.where(ranking_configuration_id: @year.id).delete_all

        assert_equal 0, Sitemaps::Books::YearRankings.new.count
      end

      test "slices by offset and limit" do
        assert_equal ["/rankings/years/2025/lists"], paths_in(offset: 1, limit: 5)
        assert_empty Sitemaps::Books::YearRankings.new.entries(offset: 2, limit: 5)
      end

      test "the registry includes it for books" do
        ::Books::PublicIndexing.stubs(:enabled?).returns(true)

        assert_includes Sitemaps::Registry.sources(:books).map(&:key), "year_rankings"
        assert_includes Sitemaps::Registry::STATIC_PATHS.fetch(:books), "/rankings/years"
        assert_not_includes Sitemaps::Registry::STATIC_PATHS.fetch(:books), "/lists/year-end"
      end
    end
  end
end
