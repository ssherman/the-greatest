# frozen_string_literal: true

namespace :books do
  namespace :author_duplicates do
    desc "Score the author duplicate check against the saved cases (real AI calls, one after another). Optional SET=sample or SET=dismissed"
    task evaluate: :environment do
      set = ENV["SET"].presence
      abort "SET must be sample or dismissed" unless [nil, "sample", "dismissed"].include?(set)

      result = Services::Books::AuthorDuplicates::Evaluate.call(
        path: Rails.root.join("../docs/data-quality/author-duplicate-cases-2026-12-16.jsonl.gz").to_s,
        expected_pairs: Services::Books::AuthorDuplicates::Evaluate::EXPECTED_PAIRS, set: set, progress: ->(line) { puts line }
      )
      data = result.data

      puts "\nexpected pairs found: #{data[:found]} of #{data[:expected]}"
      puts "dismissed pairs grouped: #{data[:dismissed_grouped].size} of #{data[:dismissed]}"
      puts "extra pairs grouped: #{data[:extra].size}"
      puts "authors whose call failed: #{data[:failed].size}"
      if data[:failed].any?
        puts "INCOMPLETE: #{data[:failed].size} #{"author".pluralize(data[:failed].size)} failed, so these scores leave their books out"
        data[:failed].each { |failure| puts "- #{failure[:author]}: #{failure[:error]}" }
      end

      {missed: "MISSED", extra: "EXTRA", dismissed_grouped: "DISMISSED BUT GROUPED"}.each do |kind, heading|
        rows = data[:details].select { |row| row[:kind] == kind }
        next if rows.empty?

        puts "\n#{heading} (#{rows.size})"
        rows.each do |row|
          puts "- #{row[:author] || "(author unknown)"}: #{row[:pair].join("-")}  #{row[:titles].map { |t| t.inspect }.join(" / ")}"
          puts "    #{[row[:confidence], row[:reason]].compact.join(": ")}" if row[:reason]
        end
      end
    end

    desc "Score the question asked before a book is created against the saved cases (about 165 real AI calls, one after another)"
    task evaluate_incoming: :environment do
      result = Services::Books::AuthorDuplicates::EvaluateIncoming.call(
        path: Rails.root.join("../docs/data-quality/author-duplicate-cases-2026-12-16.jsonl.gz").to_s,
        expected_pairs: Services::Books::AuthorDuplicates::Evaluate::EXPECTED_PAIRS, progress: ->(line) { puts line }
      )
      data = result.data

      puts "\nknown duplicates (asked #{data[:known][:asked]}):"
      %i[right_high right_lower wrong_high held_by_year none].each { |name| puts "  #{name}: #{data[:known][name]}" }
      puts "new books (asked #{data[:fresh][:asked]}):"
      %i[matched_high matched_lower held_by_year none].each { |name| puts "  #{name}: #{data[:fresh][name]}" }
      puts "pairs not asked, same title: #{data[:skipped_same_title]}"
      puts "pairs not asked, not in one sample author: #{data[:unplaced].size}"
      puts "probes whose call failed: #{data[:failed].size}"
      if data[:failed].any?
        puts "INCOMPLETE: #{data[:failed].size} #{"probe".pluralize(data[:failed].size)} failed, so these scores leave them out"
        data[:failed].each { |failure| puts "- #{failure[:author]} / #{failure[:kind]} / #{failure[:title]}: #{failure[:error]}" }
      end

      puts "\nDETAILS (#{data[:details].size})" if data[:details].any?
      data[:details].each do |row|
        puts "- #{row[:kind]} (#{row[:author]}): incoming #{row[:incoming].inspect}, the AI named #{row[:named].inspect}, right answer #{row[:right].inspect}"
        puts "    #{[row[:confidence], row[:reason]].compact.join(": ")}"
      end
    end

    desc "Queue duplicate checks: a count of the best due authors, or one author by slug. Works with the schedule off"
    task :check, [:target] => :environment do |_, args|
      if Services::Books::AuthorDuplicates::FailureBrake.on?
        puts "checks are paused: #{Services::Books::AuthorDuplicates::FailureBrake.recent_failures} failed in the last hour (look at the newest failed AI chats). Nothing queued"
        next
      end

      target = args[:target].to_s
      usage = "usage: books:author_duplicates:check[<count>|<author slug>]"
      ids = if target.match?(/\A\d+\z/) && target.to_i.positive?
        Services::Books::AuthorDuplicates::DueAuthors.ids(limit: target.to_i)
      else
        author = ::Books::Author.friendly.find(target) if target.present?
        author ? [author.id] : abort(usage)
      end

      queued_at = Time.current.to_f
      ids.each { |id| Books::AuthorDuplicates::CheckAuthorJob.perform_async(id, queued_at) }
      puts "enqueued #{ids.size} #{"author".pluralize(ids.size)}"
    rescue ActiveRecord::RecordNotFound
      abort usage
    end

    desc "The imports the author list check matched to a book we hold, newest first. Optional days (default 7) and how many to show (default 200)"
    task :import_matches, [:days, :limit] => :environment do |_, args|
      days = args[:days].presence ? Integer(args[:days], exception: false) : 7
      limit = args[:limit].presence ? Integer(args[:limit], exception: false) : 200
      abort "usage: books:author_duplicates:import_matches[<days>,<how many to show>]" unless days&.positive? && limit&.positive?

      since = days.days.ago
      rows = Services::Books::AuthorDuplicates::ImportMatches.call(since: since, limit: limit)
      # The count is of every match in the period, not of the rows shown: this listing is the only
      # place these matches are seen, so it must never look complete when it is not.
      total = [Services::Books::AuthorDuplicates::ImportMatches.count(since: since), rows.size].max
      puts "#{total} #{"import".pluralize(total)} matched to a book we hold in the last #{days} #{"day".pluralize(days)}"
      if total > rows.size
        puts "showing the newest #{rows.size}; for all of them: bin/rails \"books:author_duplicates:import_matches[#{days},#{total}]\""
      end
      rows.each do |row|
        puts "\ndecision #{row[:decision_id]}, #{row[:created_at].utc.strftime("%Y-%m-%d %H:%M")} UTC, #{row[:confidence]}, #{row[:subject] || "no subject"}"
        puts "  incoming: #{row[:incoming_title].inspect} by #{row[:incoming_authors].join(", ").presence || "?"} (#{row[:incoming_year] || "no year"})"
        puts "  matched:  #{row[:book_title].inspect} by #{row[:book_authors].join(", ").presence || "?"} (#{row[:book_year] || "no year"}), book #{row[:book_id]}"
        puts "  reason:   #{row[:reason]}"
      end
    end

    desc "Authors checked and due, and the pairs this check raised by state"
    task status: :environment do
      puts Services::Books::AuthorDuplicates::Status.call
    end
  end
end
