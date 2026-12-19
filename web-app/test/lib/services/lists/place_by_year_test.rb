require "test_helper"

module Services
  module Lists
    class PlaceByYearTest < ActiveSupport::TestCase
      setup do
        @list = lists(:books_list)
        @main = ranking_configurations(:books_global)
        @y2025 = ranking_configurations(:books_year_2025)
        RankedList.where(list: @list).destroy_all
        Services::RankingConfigurations::RequestRefresh.stubs(:call)
      end

      def place_on(config)
        RankedList.create!(list: @list, ranking_configuration: config)
      end

      test "a covered_year moves the list off the main ranking onto its year ranking" do
        place_on(@main)
        @list.update!(covered_year: 2025)

        result = PlaceByYear.call(list: @list, previous_year: nil)

        assert result.success?
        assert_equal [@y2025.id], RankedList.where(list: @list).pluck(:ranking_configuration_id)
        assert_includes result.data[:ranking_configuration_ids], @main.id
        assert_includes result.data[:ranking_configuration_ids], @y2025.id
        assert_equal @y2025, result.data[:year_ranking]
      end

      test "changing covered_year from one year to another leaves only the new year" do
        y2024 = ::Books::RankingConfiguration.create!(name: "The Best Books of 2024", global: true, primary: false, archived: false, year: 2024)
        place_on(@y2025)
        @list.update!(covered_year: 2024)

        PlaceByYear.call(list: @list, previous_year: 2025)

        assert_equal [y2024.id], RankedList.where(list: @list).pluck(:ranking_configuration_id)
      end

      test "clearing covered_year puts the list back on the main ranking whatever its status" do
        @list.update!(status: :unapproved)
        place_on(@y2025)
        @list.update!(covered_year: nil)

        PlaceByYear.call(list: @list, previous_year: 2025)

        assert_equal [@main.id], RankedList.where(list: @list).pluck(:ranking_configuration_id)
      end

      test "it requests a refresh of the year ranking for an active list, after commit" do
        @list.update!(status: :active, covered_year: 2025)
        Services::RankingConfigurations::RequestRefresh.expects(:call).with(config: @y2025).once

        PlaceByYear.call(list: @list, previous_year: nil)
      end

      test "it does not request a refresh for an unapproved list" do
        @list.update!(status: :unapproved, covered_year: 2025)
        Services::RankingConfigurations::RequestRefresh.expects(:call).never

        PlaceByYear.call(list: @list, previous_year: nil)
      end

      test "it never refreshes the main ranking" do
        place_on(@main)
        @list.update!(status: :active, covered_year: 2025)
        Services::RankingConfigurations::RequestRefresh.expects(:call).with(config: @main).never

        PlaceByYear.call(list: @list, previous_year: nil)
      end

      test "it fails and leaves placements alone when the year ranking is gone" do
        place_on(@main)
        @list.update!(covered_year: 2025)
        @y2025.update_column(:archived, true)
        Services::RankingConfigurations::RequestRefresh.expects(:call).never

        result = PlaceByYear.call(list: @list, previous_year: nil)

        refute result.success?
        assert_equal [@main.id], RankedList.where(list: @list).pluck(:ranking_configuration_id)
      end

      test "an active list moved between years refreshes both year rankings, never the main" do
        y2024 = ::Books::RankingConfiguration.create!(name: "The Best Books of 2024", global: true, primary: false, archived: false, year: 2024)
        place_on(@y2025)
        @list.update!(status: :active, covered_year: 2024)
        Services::RankingConfigurations::RequestRefresh.expects(:call).with(config: y2024).once
        Services::RankingConfigurations::RequestRefresh.expects(:call).with(config: @y2025).once
        Services::RankingConfigurations::RequestRefresh.expects(:call).with(config: @main).never

        PlaceByYear.call(list: @list, previous_year: 2025)
      end

      test "an active list whose covered_year is cleared refreshes the year it left, never the main" do
        place_on(@y2025)
        @list.update!(status: :active, covered_year: nil)
        Services::RankingConfigurations::RequestRefresh.expects(:call).with(config: @y2025).once
        Services::RankingConfigurations::RequestRefresh.expects(:call).with(config: @main).never

        PlaceByYear.call(list: @list, previous_year: 2025)
      end

      test "placing twice is a no-op" do
        @list.update!(covered_year: 2025)
        PlaceByYear.call(list: @list, previous_year: nil)

        result = PlaceByYear.call(list: @list, previous_year: 2025)

        assert_equal 1, RankedList.where(list: @list).count
        assert_empty result.data[:ranking_configuration_ids]
      end
    end
  end
end
