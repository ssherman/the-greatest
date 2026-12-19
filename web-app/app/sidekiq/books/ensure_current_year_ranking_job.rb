# frozen_string_literal: true

# Daily, so a missed January 1 run recovers the same week. Makes sure the
# current year has a ranking to place lists on. Creating an empty ranking does
# not touch the main ranking, and a year that already has one is left alone.
class Books::EnsureCurrentYearRankingJob
  include Sidekiq::Job

  def perform
    Services::RankingConfigurations::CreateYear.call(
      config_class: Books::RankingConfiguration, year: Date.current.year
    )
  end
end
