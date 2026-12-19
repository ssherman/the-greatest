# frozen_string_literal: true

require "csv"

AWARD_LIKE_NAME = /prize|award|medal|winner|shortlist|longlist|finalist/i

namespace :lists do
  desc "Set covered_year from the year ranking a list is already on (only where it is NULL). Idempotent."
  task backfill_covered_year: :environment do
    main_id = Books::RankingConfiguration.default_primary&.id
    updated = 0
    skipped = 0

    Books::RankingConfiguration.year_rankings.find_each do |config|
      config.ranked_lists.includes(:list).find_each do |ranked|
        list = ranked.list
        next if list.covered_year.present?

        if list.name.to_s.match?(AWARD_LIKE_NAME)
          puts "SKIP #{list.id} #{list.name.inspect} (needs a person (award-like name))"
          skipped += 1
          next
        end

        if list.ranked_lists.exists?(ranking_configuration_id: main_id)
          puts "SKIP #{list.id} #{list.name.inspect} (also on the main ranking)"
          skipped += 1
          next
        end

        cleared = list.yearly_award?
        list.update!(covered_year: config.year, yearly_award: false)
        puts "CLEARED yearly_award on #{list.id} #{list.name.inspect}" if cleared
        updated += 1
      end
    end

    puts "Backfilled #{updated} list(s), skipped #{skipped}."
  end

  desc "Write single-year list candidates still on the main ranking to a CSV. Usage: bin/rails lists:year_candidates[path]"
  task :year_candidates, [:path] => :environment do |_task, args|
    path = args[:path].presence || Rails.root.join("tmp", "year-list-candidates-#{Date.current.iso8601}.csv").to_s
    candidates = Services::Lists::YearListCandidates.call

    CSV.open(path, "w") do |csv|
      csv << %w[id name status year_published yearly_award num_years_covered ranking_ids name_year]
      candidates.each do |row|
        csv << [row[:id], row[:name], row[:status], row[:year_published], row[:yearly_award],
          row[:num_years_covered], row[:ranking_ids].join(" "), row[:name_year]]
      end
    end

    puts "Wrote #{candidates.size} candidate(s) to #{path}"
  end
end
