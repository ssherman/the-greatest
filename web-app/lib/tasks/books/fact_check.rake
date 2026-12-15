namespace :books do
  namespace :fact_check do
    desc "One-off: write the fact-check corrections the old rules held or refused, from the ledger " \
      "(Services::Books::FactCheck::ReplayHeld). Lists them and saves nothing unless APPLY=1."
    task replay_held: :environment do
      apply = ENV["APPLY"] == "1"
      result = Services::Books::FactCheck::ReplayHeld.call(apply: apply)
      result.data[:lines].each do |line|
        puts "book #{line.book_id} #{line.field}: #{line.old.inspect} -> #{line.new.inspect} [#{line.outcome} #{line.reason}]"
      end
      puts "#{apply ? "Written" : "Would write"}: #{result.data[:written]}, skipped: #{result.data[:skipped]}"
    end
  end
end
