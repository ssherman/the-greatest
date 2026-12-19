# frozen_string_literal: true

module Services
  module Books
    module MergeSnapshots
      # Writes the Books::MergeSnapshot of one merge. A merger calls #start before it
      # changes anything and #finish after it has destroyed the source, both inside its
      # own transaction; the recorder opens none, so the snapshot commits or rolls back
      # with the merge.
      class Recorder
        def initialize(item_type:, source_id:, target_id:)
          @item_type = item_type
          @source_id = source_id
          @target_id = target_id
        end

        # Captures `before`: the source's rows and the survivor's rows, per table.
        def start
          @before = merge_tables(
            Capture.rows(Scopes.source(@item_type), id: @source_id, type: @item_type),
            Capture.rows(Scopes.survivor(@item_type), id: @target_id, type: @item_type)
          )
        end

        # Captures `after` (every `before` row that still exists, plus the survivor's
        # rows now) and `added` (the ids in `after` that were not in `before`), then
        # saves the snapshot.
        def finish(affected_ranking_configuration_ids:)
          before_ids = ids_by_table(@before)
          after = merge_tables(
            Capture.by_ids(before_ids),
            Capture.rows(Scopes.survivor(@item_type), id: @target_id, type: @item_type)
          )
          added = ids_by_table(after).each_with_object({}) do |(table, ids), result|
            new_ids = ids - before_ids.fetch(table, [])
            result[table] = new_ids if new_ids.any?
          end

          ::Books::MergeSnapshot.create!(
            item_type: @item_type,
            source_id: @source_id,
            target_id: @target_id,
            before: @before,
            after: after,
            added: added,
            affected_ranking_configuration_ids: Array(affected_ranking_configuration_ids),
            merged_by_id: Current.acting_user&.id,
            merged_via: Current.acting_via
          )
        end

        private

        # Per table, the rows of every hash with a row listed once by id.
        def merge_tables(*captures)
          captures.each_with_object({}) do |capture, merged|
            capture.each { |table, rows| (merged[table] ||= []).concat(rows) }
          end.transform_values { |rows| rows.uniq { |row| row["id"] }.sort_by { |row| row["id"] } }
        end

        def ids_by_table(tables)
          tables.transform_values { |rows| rows.map { |row| row["id"] } }
        end
      end
    end
  end
end
