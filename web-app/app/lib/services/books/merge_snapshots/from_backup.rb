# frozen_string_literal: true

module Services
  module Books
    module MergeSnapshots
      # Builds the before/after/added of a merge made before snapshots existed, from a
      # capture of a backup taken before the merge (FromBackup.capture, run against the
      # restored backup) and the current database, so UndoMerge can undo it the same way.
      #
      # The backup is not the moment of the merge: it is hours older, and rows changed in
      # between. So the snapshot claims only what the merge is known to change:
      #   - source rows: before is the backup row. A row that still exists gets an after
      #     equal to before except the columns that named the source and now name the
      #     survivor or nothing (moved or nulled references). A row gone now has no after,
      #     so undo reinserts it.
      #   - the survivor's own row: only the columns the merger fills, where the backup and
      #     today differ, plus the alternate titles/names it absorbed from the source.
      #   - other survivor-side rows: created within WINDOW of the merge, added (undo
      #     deletes them); in the backup and updated within WINDOW, whole rows.
      # Nothing else on the survivor is claimed, so undo leaves it alone.
      class FromBackup
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        WINDOW = 2.minutes

        OWN_TABLE = {"Books::Book" => "books_books", "Books::Author" => "books_authors"}.freeze

        # The survivor columns each merger fills (reconcile_scalars), besides the array.
        FILLED_COLUMNS = {
          "Books::Book" => ::Books::Book::Merger::BLANK_FILLABLE.map(&:to_s) + %w[first_published_year provisional],
          "Books::Author" => ::Books::Author::Merger::BLANK_FILLABLE.map(&:to_s) + %w[provisional]
        }.freeze

        # The column holding the record's name, which the merger adds to the array.
        NAME_COLUMN = {"books_books" => "title", "books_authors" => "name"}.freeze

        # {"source" => rows, "survivor" => rows} for the record pair, as the Recorder
        # captures `before`. Runs against a restored backup, whose schema can be older
        # than this code: entries whose table or column it lacks are left out
        # (unavailable_entries lists them).
        def self.capture(item_type:, source_id:, target_id:)
          {
            "source" => Capture.rows(available(Scopes.source(item_type)), id: source_id.to_i, type: item_type),
            "survivor" => Capture.rows(available(Scopes.survivor(item_type)), id: target_id.to_i, type: item_type)
          }
        end

        def self.unavailable_entries(item_type)
          entries = (Scopes.source(item_type) + Scopes.survivor(item_type)).uniq
          entries - available(entries)
        end

        def self.available(entries)
          connection = ActiveRecord::Base.connection
          entries.select do |entry|
            next false unless connection.data_source_exists?(entry.table)

            columns = connection.columns(entry.table).map(&:name)
            [entry.column, entry.type_column].compact.all? { |column| columns.include?(column) }
          end
        end

        def self.call(backup:, item_type:, source_id:, target_id:, merged_at:)
          new(backup: backup, item_type: item_type, source_id: source_id, target_id: target_id, merged_at: merged_at).call
        end

        def initialize(backup:, item_type:, source_id:, target_id:, merged_at:)
          @source_rows = backup.fetch("source")
          @survivor_rows = backup.fetch("survivor")
          @item_type = item_type
          @source_id = source_id.to_i
          @target_id = target_id.to_i
          @merged_at = merged_at.is_a?(String) ? Time.iso8601(merged_at) : merged_at
          @own_table = OWN_TABLE.fetch(item_type)
        end

        def call
          source_row = find(@source_rows, @own_table, @source_id)
          backup_survivor = find(@survivor_rows, @own_table, @target_id)
          current_survivor = Capture.by_ids(@own_table => [@target_id]).fetch(@own_table, []).first
          return failure("The backup has no #{@own_table} row #{@source_id} (the source)") unless source_row
          return failure("The backup has no #{@own_table} row #{@target_id} (the survivor)") unless backup_survivor
          return failure("#{@item_type} #{@target_id}, the survivor, no longer exists") unless current_survivor

          @before = Hash.new { |hash, table| hash[table] = [] }
          @after = Hash.new { |hash, table| hash[table] = [] }
          @added = Hash.new { |hash, table| hash[table] = [] }
          @listed = Hash.new { |hash, table| hash[table] = Set.new }

          add_source_rows
          add_survivor_row(source_row, backup_survivor, current_survivor)
          add_created_survivor_rows
          add_updated_survivor_rows

          Result.new(success?: true, errors: [], data: {
            before: sorted(@before), after: sorted(@after), added: @added.transform_values(&:sort),
            affected_ranking_configuration_ids: affected_ranking_configuration_ids
          })
        end

        private

        def add_source_rows
          current = index(Capture.by_ids(@source_rows.transform_values { |rows| rows.map { |row| row["id"] } }))
          @source_rows.each do |table, rows|
            rows.each do |row|
              list(@before, table, row)
              now = current.dig(table, row["id"])
              list(@after, table, source_after(row, now)) if now
            end
          end
        end

        # The backup row with each reference to the source that now names the survivor,
        # or nothing, taken from today's row.
        def source_after(row, now)
          row.to_h do |column, value|
            moved = column != "id" && value == @source_id && now.key?(column) && [@target_id, nil].include?(now[column])
            [column, moved ? now[column] : value]
          end
        end

        def add_survivor_row(source_row, backup_row, current_row)
          before = {"id" => @target_id}
          after = {"id" => @target_id}
          (FILLED_COLUMNS.fetch(@item_type) & backup_row.keys & current_row.keys).each do |column|
            next if backup_row[column] == current_row[column]

            before[column] = backup_row[column]
            after[column] = current_row[column]
          end

          array = UndoMerge::Restore::ARRAY_COLUMNS.fetch(@own_table)
          if current_row.key?(array)
            absorbed = absorbed_names(source_row, array) - Array(backup_row[array])
            unabsorbed = Array(current_row[array]) - absorbed
            if unabsorbed != Array(current_row[array])
              before[array] = unabsorbed
              after[array] = current_row[array]
            end
          end

          list(@before, @own_table, before)
          list(@after, @own_table, after)
        end

        def absorbed_names(source_row, array)
          ([source_row[NAME_COLUMN.fetch(@own_table)]] + Array(source_row[array])).map { |name| name.to_s.strip }.compact_blank
        end

        # Rows on the survivor now that the merge wrote: undo deletes them.
        def add_created_survivor_rows
          survivor_now.each do |table, rows|
            rows.each do |row|
              next if listed?(table, row["id"]) || !in_window?(row["created_at"])

              list(@after, table, row)
              @added[table] << row["id"]
            end
          end
        end

        # Survivor rows from the backup that the merge changed: whole rows, before as
        # they were in the backup, after as they are now.
        def add_updated_survivor_rows
          rows = @survivor_rows.except(@own_table)
          current = index(Capture.by_ids(rows.transform_values { |table_rows| table_rows.map { |row| row["id"] } }))
          rows.each do |table, table_rows|
            table_rows.each do |row|
              now = current.dig(table, row["id"])
              next if now.nil? || listed?(table, row["id"]) || !in_window?(now["updated_at"])

              list(@before, table, row)
              list(@after, table, now)
            end
          end
        end

        def survivor_now
          Capture.rows(Scopes.survivor(@item_type), id: @target_id, type: @item_type).except(@own_table)
        end

        def affected_ranking_configuration_ids
          from_backup = Array(@source_rows["ranked_items"]).map { |row| row["ranking_configuration_id"] }
          now = ::RankedItem.where(item_type: @item_type, item_id: @target_id).pluck(:ranking_configuration_id)
          (from_backup + now).compact.uniq.sort
        end

        def list(side, table, row)
          side[table] << row
          @listed[table] << row["id"]
        end

        def listed?(table, id) = @listed[table].include?(id)

        def in_window?(timestamp)
          return false if timestamp.blank?

          (ActiveSupport::TimeZone["UTC"].parse(timestamp) - @merged_at).abs <= WINDOW
        end

        def find(captured, table, id)
          Array(captured[table]).find { |row| row["id"] == id }
        end

        def index(captured)
          captured.transform_values { |rows| rows.index_by { |row| row["id"] } }
        end

        def sorted(side)
          side.reject { |_table, rows| rows.empty? }.transform_values { |rows| rows.sort_by { |row| row["id"] } }
        end

        def failure(message)
          Result.new(success?: false, data: nil, errors: [message])
        end
      end
    end
  end
end
