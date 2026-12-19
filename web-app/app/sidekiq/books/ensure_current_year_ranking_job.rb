# frozen_string_literal: true

# Daily, so a missed January 1 run recovers the same week. Makes sure the
# current year has a ranking to place lists on. Creating an empty ranking does
# not touch the main ranking, and a year that already has one is left alone.
#
# The year backfill runs first: until old "The Best Books of YYYY" rankings have
# their year set, year_rankings is empty and the new year would be seeded from
# the main ranking instead of the latest year ranking. A failure raises so
# Sidekiq retries and reports it.
class Books::EnsureCurrentYearRankingJob
  include Sidekiq::Job

  def perform
    Services::RankingConfigurations::BackfillYears.call(config_class: Books::RankingConfiguration)

    result = Services::RankingConfigurations::CreateYear.call(
      config_class: Books::RankingConfiguration, year: Date.current.year
    )
    raise "Could not ensure the #{Date.current.year} books ranking: #{result.errors.to_sentence}" unless result.success?

    result
  end
end
