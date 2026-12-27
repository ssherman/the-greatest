# frozen_string_literal: true

require "test_helper"

module Services
  module RankingConfigurations
    class CreateYearTest < ActiveSupport::TestCase
      setup do
        @main = ranking_configurations(:books_global)
        @year_2025 = ranking_configurations(:books_year_2025)
      end

      def create_year(year)
        CreateYear.call(config_class: ::Books::RankingConfiguration, year: year)
      end

      test "copies exponent and bonus pool from the latest year ranking, not the main one" do
        created = create_year(1999).data[:ranking_configuration]

        assert_equal @year_2025.exponent, created.exponent
        assert_equal @year_2025.bonus_pool_percentage, created.bonus_pool_percentage
        assert_not_equal @main.bonus_pool_percentage, created.bonus_pool_percentage
      end

      test "copies the fixed typical list length from the latest year ranking" do
        @year_2025.update_columns(typical_list_length: 35)

        assert_equal 35, create_year(1999).data[:ranking_configuration].typical_list_length
      end

      test "names the ranking and leaves it global, unpublished and not primary" do
        result = create_year(1999)
        created = result.data[:ranking_configuration]

        assert result.success?
        assert result.data[:created]
        assert_equal "The Best Books of 1999", created.name
        assert_equal 1999, created.year
        assert_nil created.published_at
        assert created.global
        assert_not created.primary
        assert_not created.archived
      end

      test "forces the date penalty off" do
        created = create_year(1999).data[:ranking_configuration]

        assert_equal false, created.apply_list_dates_penalty
      end

      test "copies the source penalties plus the main ranking's missing ones, minus time-scope penalties" do
        source_only = ::Global::Penalty.create!(name: "Source only #{SecureRandom.hex(4)}", category: :voter_expertise)
        main_only = ::Global::Penalty.create!(name: "Main only #{SecureRandom.hex(4)}", category: :voter_expertise)
        time_scope = penalties(:books_one_year_penalty)
        years_covered = ::Global::Penalty.create!(name: "Years #{SecureRandom.hex(4)}", dynamic_type: :num_years_covered, category: nil)
        ::PenaltyApplication.create!(penalty: source_only, ranking_configuration: @year_2025, value: 11)
        ::PenaltyApplication.create!(penalty: main_only, ranking_configuration: @main, value: 22)
        ::PenaltyApplication.create!(penalty: time_scope, ranking_configuration: @main, value: 33)
        ::PenaltyApplication.create!(penalty: years_covered, ranking_configuration: @main, value: 44)

        created = create_year(1999).data[:ranking_configuration]

        assert_equal 11, created.penalty_applications.find_by(penalty: source_only).value
        assert_equal 22, created.penalty_applications.find_by(penalty: main_only).value
        assert_not_includes created.penalties, time_scope
        assert_not_includes created.penalties, years_covered
      end

      test "a second call returns the existing ranking and makes no second row" do
        first = create_year(1999)

        assert_no_difference -> { ::Books::RankingConfiguration.count } do
          second = create_year(1999)

          assert second.success?
          assert_not second.data[:created]
          assert_equal first.data[:ranking_configuration], second.data[:ranking_configuration]
        end
      end

      test "copies from the main ranking when no year ranking exists" do
        @year_2025.destroy!

        created = create_year(1999).data[:ranking_configuration]

        assert_equal @main.exponent, created.exponent
        assert_equal @main.bonus_pool_percentage, created.bonus_pool_percentage
        assert_equal false, created.apply_list_dates_penalty
      end

      test "fails when there is nothing to copy from" do
        @year_2025.destroy!
        @main.update_columns(primary: false)

        result = create_year(1999)

        assert_not result.success?
        assert_not_empty result.errors
      end
    end
  end
end
