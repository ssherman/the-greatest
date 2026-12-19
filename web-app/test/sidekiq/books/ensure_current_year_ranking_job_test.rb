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
end
