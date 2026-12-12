namespace :books do
  namespace :buy_links do
    desc "Import legacy Bookshop.org EANs as buy links: books:buy_links:import_legacy_bookshop[dry_run|apply]"
    task :import_legacy_bookshop, [:mode] => :environment do |_task, args|
      dry_run = case args[:mode]
      when "dry_run" then true
      when "apply" then false
      else abort "usage: books:buy_links:import_legacy_bookshop[dry_run|apply]"
      end

      unless dry_run
        Books::LegacyBookshopImportJob.perform_async
        puts "queued Books::LegacyBookshopImportJob on the low queue. The counts are logged by the worker when it finishes."
        next
      end

      result = Services::Books::BuyLinks::LegacyBookshopImport.call(dry_run: true)
      abort "import failed: #{result.errors.join("; ")}" unless result.success?

      puts "dry run (nothing written):"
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
