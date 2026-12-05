namespace :books do
  namespace :titles do
    desc "One-off: join titles cut inside their brackets and take closing series or format notes off titles and " \
      "subtitles (Services::Books::Titles::RepairNotes). DRY_RUN=1 lists the changes and saves nothing."
    task repair_notes: :environment do
      dry_run = ENV["DRY_RUN"].present?
      result = Services::Books::Titles::RepairNotes.call(dry_run: dry_run)
      result.data[:changes].each do |change|
        puts "#{change[:id]}\t#{change[:from].compact.join(" || ")}\t=> #{change[:to].compact.join(" || ")}"
      end
      puts "#{dry_run ? "would change" : "changed"} #{result.data[:changed]} books"
    end

    desc "One-off: clear subtitles the title already ends with (Services::Books::Titles::ClearDuplicateSubtitles). " \
      "Without APPLY it lists up to 50 and saves nothing; APPLY=1 enqueues Books::ClearDuplicateSubtitlesJob."
    task clear_duplicate_subtitles: :environment do
      if ENV["APPLY"].present?
        Books::ClearDuplicateSubtitlesJob.perform_async
        puts "queued Books::ClearDuplicateSubtitlesJob"
      else
        result = Services::Books::Titles::ClearDuplicateSubtitles.call(dry_run: true)
        result.data[:changes].first(50).each { |c| puts "#{c[:id]}\t#{c[:title]}\t#{c[:subtitle]}" }
        puts "would clear #{result.data[:changed]} books (#{result.data[:skipped_protected]} protected, skipped)"
      end
    end
  end
end
