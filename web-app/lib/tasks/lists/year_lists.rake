# frozen_string_literal: true

require "csv"

AWARD_LIKE_NAME = /prize|award|medal|winner|shortlist|longlist|finalist/i unless defined?(AWARD_LIKE_NAME)

namespace :lists do
  desc "Set covered_year from the year ranking a list is already on (only where it is NULL). Idempotent."
  task backfill_covered_year: :environment do
    year_ids = Books::RankingConfiguration.year_rankings.pluck(:id)
    updated = 0
    skipped = 0
    failed = 0
    skip = lambda do |list, reason|
      puts "SKIP #{list.id} #{list.name.inspect} (#{reason})"
      skipped += 1
    end
    seen = Set.new

    Books::RankingConfiguration.year_rankings.find_each do |config|
      config.ranked_lists.includes(:list).find_each do |ranked|
        list = ranked.list
        next if list.covered_year.present?
        next unless seen.add?(list.id)

        year_count = list.ranked_lists.where(ranking_configuration_id: year_ids).count
        if year_count > 1
          skip.call(list, "on #{year_count} year rankings, needs a person")
        elsif list.name.to_s.match?(AWARD_LIKE_NAME)
          skip.call(list, "needs a person (award-like name)")
        elsif list.ranked_lists.where.not(ranking_configuration_id: year_ids).exists?
          skip.call(list, "also on a ranking that is not a year ranking")
        else
          cleared = list.yearly_award?
          begin
            list.update!(covered_year: config.year, yearly_award: false)
          rescue ActiveRecord::RecordInvalid => e
            puts "FAILED #{list.id} #{e.record.errors.full_messages.join("; ")}"
            failed += 1
            next
          end
          puts "CLEARED yearly_award on #{list.id} #{list.name.inspect}" if cleared
          updated += 1
        end
      end
    end

    puts "Backfilled #{updated} list(s), skipped #{skipped}, failed #{failed}."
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
