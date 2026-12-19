# frozen_string_literal: true

require "test_helper"

class Books::EnsureCurrentYearRankingJobTest < ActiveSupport::TestCase
  test "creates the current year's ranking" do
    assert_difference -> { ::Books::RankingConfiguration.year_rankings.where(year: Date.current.year).count }, 1 do
      Books::EnsureCurrentYearRankingJob.new.perform
    end
  end

  test "a second run creates nothing" do
    Books::EnsureCurrentYearRankingJob.new.perform

    assert_no_difference -> { ::Books::RankingConfiguration.count } do
      Books::EnsureCurrentYearRankingJob.new.perform
    end
  end

  test "leaves the main ranking untouched" do
    main = ranking_configurations(:books_global)

    assert_no_changes -> { main.reload.updated_at } do
      Books::EnsureCurrentYearRankingJob.new.perform
    end
  end

  test "backfills an unset year ranking before creating, so the new year copies it not the main ranking" do
    ranking_configurations(:books_year_2025).update_columns(year: nil)

    Books::EnsureCurrentYearRankingJob.new.perform

    assert_equal 2025, ranking_configurations(:books_year_2025).reload.year
    created = ::Books::RankingConfiguration.year_ranking_for(Date.current.year)
    assert_equal 6.0, created.bonus_pool_percentage.to_f
    assert_not_equal ranking_configurations(:books_global).bonus_pool_percentage, created.bonus_pool_percentage
  end

  test "raises when creating the year fails" do
    failure = Services::RankingConfigurations::CreateYear::Result.new(success?: false, data: nil, errors: ["boom"])
    Services::RankingConfigurations::CreateYear.stubs(:call).returns(failure)

    error = assert_raises(RuntimeError) { Books::EnsureCurrentYearRankingJob.new.perform }
    assert_match(/boom/, error.message)
  end
end
