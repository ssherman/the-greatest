# frozen_string_literal: true

namespace :books do
  namespace :author_duplicates do
    # The 35 duplicates found by hand in the 2026-12-16 sample: [duplicate id, the book it duplicates].
    expected_pairs = [
      [96832, 50465], [127510, 16685], [97640, 28702], [128133, 2643], [115012, 2561], [75370, 12929],
      [113194, 77186], [169308, 10216], [127347, 36295], [121995, 25908], [141547, 2001], [113624, 40995],
      [177849, 2649], [27158, 25242], [25243, 61804], [177838, 61804], [127447, 97793], [127270, 25930],
      [127429, 1571], [127577, 44025], [73901, 4446], [96843, 5797], [127268, 78948], [127608, 78822],
      [122117, 99], [127568, 1930], [127614, 3342], [169177, 46425], [169338, 51257], [169130, 71249],
      [177351, 46855], [177475, 133320], [125935, 9441], [115555, 9441], [169586, 25990]
    ].freeze

    desc "Score the author duplicate check against the saved cases (real AI calls, one after another). Optional SET=sample or SET=dismissed"
    task evaluate: :environment do
      set = ENV["SET"].presence
      abort "SET must be sample or dismissed" unless [nil, "sample", "dismissed"].include?(set)

      result = Services::Books::AuthorDuplicates::Evaluate.call(
        path: Rails.root.join("../docs/data-quality/author-duplicate-cases-2026-12-16.jsonl.gz").to_s,
        expected_pairs: expected_pairs, set: set, progress: ->(line) { puts line }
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

    desc "Authors checked and due, and the pairs this check raised by state"
    task status: :environment do
      puts Services::Books::AuthorDuplicates::Status.call
    end
  end
end
