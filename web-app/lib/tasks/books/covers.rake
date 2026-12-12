namespace :books do
  namespace :covers do
    desc "Remove book and edition images that fail the cover size rules: books:covers:remove_junk[dry_run|apply] with an optional second argument too_small or bad_shape"
    task :remove_junk, [:mode, :only_reason] => :environment do |_task, args|
      only_reason = args[:only_reason].presence
      if only_reason && Services::Books::Covers::RemoveJunk::REASONS.exclude?(only_reason)
        abort "usage: books:covers:remove_junk[dry_run|apply,too_small|bad_shape] (unknown reason #{only_reason.inspect})"
      end

      case args[:mode]
      when "dry_run"
        result = Services::Books::Covers::RemoveJunk.call(only_reason: only_reason)
        puts "dry run (nothing destroyed)#{" for #{only_reason} only" if only_reason}:"
        puts "  by parent type: #{result.data[:by_parent_type]}"
        result.data[:by_size_by_parent_type].each { |type, sizes| puts "  by size, #{type}: #{sizes}" }
        puts "  by size (all): #{result.data[:by_size]}"
        puts "  by month: #{result.data[:by_month]}"
        puts "  unknown dimensions (left alone): #{result.data[:unknown_dimensions]}"
      when "apply"
        Books::Covers::RemoveJunkJob.perform_async(nil, only_reason)
        puts "queued Books::Covers::RemoveJunkJob#{" (#{only_reason} only)" if only_reason} on the low queue. The counts are logged by the worker when it finishes."
      else
        abort "usage: books:covers:remove_junk[dry_run|apply,too_small|bad_shape]"
      end
    end

    desc "Promote unused edition covers onto books with no usable cover: books:covers:promote_edition_covers[dry_run|apply]"
    task :promote_edition_covers, [:mode] => :environment do |_task, args|
      case args[:mode]
      when "dry_run"
        scope = ::Books::Book.where(Services::Books::Covers::Rules.needs_cover_sql)
          .where(id: ::Books::Edition.joins(:images).select(:book_id))
        puts "dry run (nothing changed): #{scope.count} books have no usable cover and an edition image."
      when "apply"
        Books::Covers::PromoteEditionCoversJob.perform_async
        puts "queued Books::Covers::PromoteEditionCoversJob on the low queue; it re-enqueues itself 500 books at a time."
      else
        abort "usage: books:covers:promote_edition_covers[dry_run|apply]"
      end
    end

    desc "Read the cover URL from stored Goodreads pages (queues a self-continuing job on low)"
    task reparse_goodreads_pages: :environment do
      Books::Covers::ReparseGoodreadsPagesJob.perform_async
      puts "queued Books::Covers::ReparseGoodreadsPagesJob on the low queue; it re-enqueues itself 500 pages at a time."
    end

    desc "Pause or resume the cover sweep without a deploy: books:covers:sweep[pause|resume]"
    task :sweep, [:action] => :environment do |_task, args|
      switch = Services::Books::Covers::Sweep::Switch.new
      case args[:action]
      when "pause" then switch.pause!
      when "resume" then switch.resume!
      else abort "usage: books:covers:sweep[pause|resume]"
      end
      enabled = Rails.application.config.x.book_covers.sweep_enabled
      puts "cover sweep #{switch.paused? ? "paused" : "resumed"}#{" (but BOOKS_COVER_SWEEP_ENABLED turns it off on this deploy)" unless enabled}"
    end

    desc "Read-only: whether the cover sweep is on and where its pacing stands"
    task sweep_status: :environment do
      settings = Rails.application.config.x.book_covers
      sweep = Services::Books::Covers::Sweep
      budget = sweep::FetchBudget.new
      parked = sweep::Parked.new
      reopens_at = Books::Goodreads::FetchGate.new.reopens_at

      puts "sweep enabled: #{settings.sweep_enabled ? "yes" : "no"}#{" (PAUSED: books:covers:sweep[resume] starts it)" if sweep::Switch.new.paused?}"
      puts "goodreads budget today: #{settings.sweep_daily_goodreads_fetches.to_i - budget.remaining} used, #{budget.remaining} remaining"
      puts "goodreads gate: #{reopens_at ? "refusing ordinary turns until #{reopens_at} (the sweep waits by design)" : "open"}"
      puts "fetching slots: #{sweep::Fetching.new.ids.size} of #{settings.sweep_max_waiting_fetches}"
      puts "parked: #{parked.size}"
      parked.oldest(5).each { |id, parked_at| puts "  book #{id} parked at #{parked_at.utc.iso8601}" }
      puts "in flight: #{sweep::InFlight.new.ids.size}"
      puts "book_covers queue: #{Sidekiq::Queue.new("book_covers").size}"
    end

    desc "Delete the sweep's ledger rows so the cover sweep tries books again: books:covers:resweep[ids|all] (ids space-separated)"
    task :resweep, [:ids] => :environment do |_task, args|
      spec = args[:ids].to_s.strip
      abort "usage: books:covers:resweep[ids|all]" if spec.empty?

      rows = Enrichment.where(enrichable_type: "Books::Book", kind: Services::Books::Covers::Ledger::KIND, provider: "sweep")
      unless spec == "all"
        ids = spec.split
        abort "usage: books:covers:resweep[ids|all] (ids are numbers)" unless ids.all? { |id| id.match?(/\A\d+\z/) }
        rows = rows.where(enrichable_id: ids.map(&:to_i))
      end
      puts "deleting #{rows.count} sweep rows for #{rows.distinct.count(:enrichable_id)} books"
      rows.delete_all
    end
  end
end
