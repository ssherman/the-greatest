namespace :books do
  namespace :buy_links do
    desc "Import legacy Bookshop.org EANs as buy links: books:buy_links:import_legacy_bookshop[dry_run|apply]"
    task :import_legacy_bookshop, [:mode] => :environment do |_task, args|
      dry_run = case args[:mode]
      when "dry_run" then true
      when "apply" then false
      else abort "usage: books:buy_links:import_legacy_bookshop[dry_run|apply]"
      end

      result = Services::Books::BuyLinks::LegacyBookshopImport.call(dry_run: dry_run)
      abort "import failed: #{result.errors.join("; ")}" unless result.success?

      puts "#{dry_run ? "dry run (nothing written)" : "applied"}:"
      result.data.each { |key, count| puts "  #{key}: #{count}" }
    end

    desc "Fill buy links from current editions for every book with editions (queues a self-continuing job on :low)"
    task backfill: :environment do
      Books::BuyLinksBackfillJob.perform_async(0)
      puts "queued Books::BuyLinksBackfillJob from id 0 on the low queue; it re-enqueues itself 500 books " \
        "at a time over #{::Books::Book.where(id: ::Books::Edition.select(:book_id)).count} books with editions."
    end
  end
end
