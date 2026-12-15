# Country cleanup (config/books/country_cleanup.yml). Dry run by default; APPLY=1 writes.
# MAP=path overrides the file. Re-running is safe: finished slugs are skipped.
namespace :books do
  namespace :countries do
    desc "Merge and delete countries per the cleanup map (dry run; APPLY=1 applies; MAP=path overrides)"
    task cleanup: :environment do
      apply = ENV["APPLY"] == "1"
      map = ENV["MAP"].present? ? Services::Books::Countries::CleanupMap.load(ENV["MAP"]) : Services::Books::Countries::CleanupMap.load
      result = Services::Books::Countries::Cleanup.call(map: map, apply: apply)
      unless result.success?
        ids = result.data && result.data[:book_ids_touched]
        warn "Book ids already touched before the failure: #{ids.sort.join(",")}" if ids.present?
        abort result.errors.join("\n")
      end
      d = result.data
      puts(apply ? "APPLYING country cleanup" : "DRY RUN (APPLY=1 to write)")
      d[:actions].each do |a|
        target = Array(a[:into]).join(", ")
        puts "  #{a[:action]} #{a[:slug]} -> #{target}: #{a[:books]} books, #{a[:authors]} authors, #{a[:saved_searches]} saved searches"
      end
      puts "#{d[:actions].size} actions, #{d[:skipped].size} skipped (not present)."
      puts "#{d[:book_ids_left_without_origin].size} books left without an origin#{" (predicted)" unless apply}."
      if d[:book_ids_left_without_origin].any?
        puts "Book ids left without an origin#{" (predicted)" unless apply}: #{d[:book_ids_left_without_origin].sort.join(",")}"
      end
      puts "Next: run books:origin:drop_placeholders (then APPLY=1), then books:origin:codex_prompt EXTRA_IDS=<those ids> (or EXTRA_IDS_FILE=path) to re-judge them and every multi-origin book."
    end

    desc "Set country region tags from config/books/country_labels.yml (dry run; APPLY=1 applies; LABELS=path overrides)"
    task labels: :environment do
      apply = ENV["APPLY"] == "1"
      result = if ENV["LABELS"].present?
        Services::Books::Countries::Labels.call(path: ENV["LABELS"], apply: apply)
      else
        Services::Books::Countries::Labels.call(apply: apply)
      end
      abort result.errors.join("\n") unless result.success?
      d = result.data
      puts(apply ? "APPLYING country labels" : "DRY RUN (APPLY=1 to write)")
      puts "Label changes (#{d[:changes].size}):"
      d[:changes].each { |c| puts "  #{c[:slug]}: #{c[:from].inspect} -> #{c[:to].inspect}" }
      puts "Missing from file, labels kept (#{d[:missing_from_file].size}): #{d[:missing_from_file].join(", ")}"
      puts "In file but no such country (#{d[:unknown_in_file].size}): #{d[:unknown_in_file].join(", ")}"
      puts "Lists crossing the western penalty threshold (#{d[:crossings].size}):"
      d[:crossings].each { |x| puts "  ##{x[:list_id]} #{x[:name]}: #{x[:before]}% -> #{x[:after]}%" }
    end
  end

  namespace :countries do
    desc "Print each list's western percentage as CSV (list_id,name,percentage_western); OUT=path writes a file"
    task western_baseline: :environment do
      require "csv"
      rows = Services::Books::Countries::WesternBaseline.call.data[:rows]
      csv = CSV.generate do |out|
        out << %w[list_id name percentage_western]
        rows.each { |r| out << [r[:list_id], r[:name], r[:percentage_western]] }
      end
      if ENV["OUT"].present?
        File.write(ENV["OUT"], csv)
        warn "Wrote #{rows.size} lists to #{ENV["OUT"]}"
      else
        puts csv
      end
    end
  end

  namespace :origin do
    desc "Drop Unknown/Multiple from books that also have a real origin (dry run; APPLY=1 writes)"
    task drop_placeholders: :environment do
      apply = ENV["APPLY"] == "1"
      result = Services::Books::Origin::DropPlaceholders.call(apply: apply)
      abort result.errors.join("\n") unless result.success?
      ids = result.data[:book_ids]
      puts apply ? "APPLYING placeholder drop" : "DRY RUN (APPLY=1 to write)"
      puts "#{result.data[:links_removed]} placeholder rows on #{ids.size} books that also have a real origin."
      puts "Book ids: #{ids.join(",")}" if ids.any?
    end

    desc "Print the Codex prompt for multi-origin books plus EXTRA_IDS=1,2 / EXTRA_IDS_FILE=path (OUT=path writes it to a file)"
    task codex_prompt: :environment do
      text = ENV["EXTRA_IDS"].to_s
      if ENV["EXTRA_IDS_FILE"].present?
        abort "EXTRA_IDS_FILE not found: #{ENV["EXTRA_IDS_FILE"]}" unless File.file?(ENV["EXTRA_IDS_FILE"])
        text += "," + File.read(ENV["EXTRA_IDS_FILE"])
      end
      extra = begin
        Services::Books::Origin::CodexPrompt.parse_ids(text)
      rescue ArgumentError => e
        abort e.message
      end
      result = Services::Books::Origin::CodexPrompt.call(extra_ids: extra)
      abort result.errors.join("\n") unless result.success?
      prompt = result.data[:prompt]
      if ENV["OUT"].present?
        File.write(ENV["OUT"], prompt)
        warn "Wrote prompt to #{ENV["OUT"]}"
      else
        puts prompt
      end
      warn "#{result.data[:book_ids].size} books in the prompt"
    end
  end
end
