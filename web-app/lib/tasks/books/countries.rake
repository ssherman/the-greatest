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
        puts "  #{a[:action]} #{a[:slug]} -> #{target}: #{a[:books]} books, #{a[:authors]} authors"
      end
      puts "#{d[:actions].size} actions, #{d[:skipped].size} skipped (not present)."
      puts "#{d[:book_ids_left_without_origin].size} books left without an origin."
      puts "Next: run the book origin prompt task to re-judge those books." if d[:book_ids_left_without_origin].any?
    end
  end
end
