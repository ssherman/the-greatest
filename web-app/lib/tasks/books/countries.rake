# Country cleanup (config/books/country_cleanup.yml). Dry run by default; APPLY=1 writes.
# MAP=path overrides the file. Re-running is safe: finished slugs are skipped.
namespace :books do
  namespace :countries do
    desc "Merge and delete countries per the cleanup map (dry run; APPLY=1 applies; MAP=path overrides)"
    task cleanup: :environment do
      apply = ENV["APPLY"] == "1"
      map = ENV["MAP"].present? ? Services::Books::Countries::CleanupMap.load(ENV["MAP"]) : Services::Books::Countries::CleanupMap.load
      result = Services::Books::Countries::Cleanup.call(map: map, apply: apply)
      abort result.errors.join("\n") unless result.success?
      d = result.data
      puts(apply ? "APPLYING country cleanup" : "DRY RUN (APPLY=1 to write)")
      d[:actions].each do |a|
        target = Array(a[:into]).join(", ")
        puts "  #{a[:action]} #{a[:slug]} -> #{target}: #{a[:books]} books, #{a[:authors]} authors, #{a[:saved_searches]} saved searches"
      end
      puts "#{d[:actions].size} actions, #{d[:skipped].size} skipped (not present)."
      puts "#{d[:book_ids_left_without_origin].size} books left without an origin."
      puts "Next: run books:origin:codex_prompt to re-judge those books."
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

  namespace :origin do
    desc "Print the Codex prompt that re-judges books without exactly one origin (OUT=path writes it to a file)"
    task codex_prompt: :environment do
      result = Services::Books::Origin::CodexPrompt.call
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
