# frozen_string_literal: true

# A merge made before snapshots existed has no Books::MergeSnapshot, so undo_merge
# cannot undo it. These two tasks build one from a backup taken before the merge
# (Services::Books::MergeSnapshots::FromBackup):
#   1. capture, locally, with DATABASE_URL pointing at the restored backup;
#   2. load_from_backup, where the merge happened, with the file capture wrote.
# Then run undo_merge as for any merge: dry run first.
# What the backup says the merge did, in words an operator can check against production
# before the dry run: rows the undo will delete, columns it will change back, rows it
# will reinsert.
def print_changes(data)
  (data[:before].keys | data[:after].keys | data[:added].keys).sort.each do |table|
    before = Array(data[:before][table]).index_by { |row| row["id"] }
    after = Array(data[:after][table]).index_by { |row| row["id"] }
    added = Array(data[:added][table])
    puts "#{table}:" if added.any? || before.any? || after.any?
    puts "  will be deleted (added by the merge): ids #{added.inspect}" if added.any?
    gone = before.keys - after.keys
    puts "  will be reinserted (absent after the merge): ids #{gone.sort.inspect}" if gone.any?
    (before.keys & after.keys).sort.each do |id|
      diffs = before[id].keys.select { |column| after[id].key?(column) && before[id][column] != after[id][column] }
        .reject { |column| %w[created_at updated_at].include?(column) }
      next if diffs.empty?
      puts "  id #{id} changes back: " + diffs.map { |column| "#{column}: #{after[id][column].inspect} -> #{before[id][column].inspect}" }.join("; ")
    end
  end
end

namespace :books do
  namespace :merge_snapshots do
    desc "Write the source's and survivor's rows, as a merge snapshot captures them, to a JSON file. Run against a restored backup"
    task :capture, [:item_type, :source_id, :target_id, :out_path] => :environment do |_task, args|
      from_backup = Services::Books::MergeSnapshots::FromBackup
      from_backup.unavailable_entries(args[:item_type]).each do |entry|
        puts "Skipped #{entry.table}.#{entry.column}: not in this database"
      end

      captured = from_backup.capture(item_type: args[:item_type], source_id: args[:source_id], target_id: args[:target_id])
      File.write(args[:out_path], JSON.generate(captured))

      captured.each do |side, tables|
        puts "#{side}:"
        tables.each { |table, rows| puts "  #{table.ljust(40)} #{rows.size}" }
      end
      puts "Wrote #{args[:out_path]}"
    end

    desc "Create the live merge snapshot of a merge made before snapshots existed, from a capture file. Then dry-run undo_merge"
    task :load_from_backup, [:item_type, :source_id, :target_id, :merged_at, :backup_path] => :environment do |_task, args|
      if Books::MergeSnapshot.live.exists?(item_type: args[:item_type], source_id: args[:source_id])
        raise "#{args[:item_type]} #{args[:source_id]} already has a live snapshot; refusing to create another"
      end

      result = Services::Books::MergeSnapshots::FromBackup.call(
        backup: JSON.parse(File.read(args[:backup_path])), item_type: args[:item_type],
        source_id: args[:source_id], target_id: args[:target_id], merged_at: args[:merged_at]
      )
      raise "books:merge_snapshots:load_from_backup: #{result.errors.join("; ")}" unless result.success?

      data = result.data
      (data[:before].keys | data[:after].keys | data[:added].keys).sort.each do |table|
        counts = %i[before after added].map { |side| "#{side} #{Array(data[side][table]).size}" }
        puts "#{table.ljust(40)} #{counts.join("  ")}"
      end

      print_changes(data)

      snapshot = Books::MergeSnapshot.create!(
        item_type: args[:item_type], source_id: args[:source_id], target_id: args[:target_id],
        before: data[:before], after: data[:after], added: data[:added],
        affected_ranking_configuration_ids: data[:affected_ranking_configuration_ids], merged_via: :api
      )
      puts "Created Books::MergeSnapshot #{snapshot.id}. Dry-run undo_merge for #{args[:item_type]} #{args[:source_id]} next."
    end
  end
end
