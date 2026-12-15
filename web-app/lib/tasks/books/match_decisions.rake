# frozen_string_literal: true

namespace :books do
  namespace :match_decisions do
    desc "Unflag high-confidence AI book creates (never marks them reviewed). Dry run unless APPLY=1"
    task unflag_confident_creates: :environment do
      apply = ENV["APPLY"] == "1"
      result = ::Services::MatchDecisions::UnflagConfidentCreates.call(apply: apply)
      abort "books:match_decisions:unflag_confident_creates: #{result.errors.join("; ")}" unless result.success?

      data = result.data
      puts "DRY RUN" unless apply
      puts "High-confidence AI book creates to unflag: #{data[:total]}"
      data[:by_subject].each { |type, count| puts "  #{type}: #{count}" }
      puts(apply ? "Applied." : "Dry run. Re-run with APPLY=1 to apply.")
    end
  end
end
