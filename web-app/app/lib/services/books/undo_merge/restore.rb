# frozen_string_literal: true

module Services
  module Books
    class UndoMerge
      # The row walk of an undo: compares each row three ways, B (the snapshot's
      # `before`), A (its `after`) and C (the row now), and puts back what the merge
      # changed only where C still equals A. Everything it does not put back is listed
      # in the report's held_back, with the reason.
      #
      #   B  A  C
      #   y  n  n   the merge deleted it: insert B
      #   y  n  y   something took its id: held back, unique_clash
      #   y  y  y   per column where B and A differ: C = A sets B, else changed_since
      #   y  y  n   deleted since: held back, gone
      #   n  y  y   the merge created it: delete when C = A, else changed_since
      #   n  y  n   deleted since: nothing to do
      #
      # Rows the merge created are deleted first, children before parents, so none of
      # them holds a unique slot a restored row needs. Then each table, parents first
      # (Scopes order), moves its rows back before inserting, so a row leaving the
      # survivor frees its slot before a survivor row is reinserted.
      #
      # Each write runs in its own savepoint: a write the database refuses (a unique
      # index, or a foreign key to a row deleted since) is rolled back alone and held
      # back, and the rest of the undo goes on.
      class Restore
        # Never compared and never held back; a row the undo writes gets updated_at now.
        TIMESTAMPS = %w[created_at updated_at].freeze

        # Columns the model computes from other columns on save (Books::Author#set_name_keys).
        # The walk's raw SQL skips that callback, so these are never compared or held
        # back; recompute_derived rebuilds them from the restored columns instead.
        DERIVED = {"books_authors" => %w[name_keys]}.freeze

        # Arrays a later merge also appends to: undo removes what this merge added and
        # keeps the rest, instead of holding the whole column back.
        ARRAY_COLUMNS = {"books_books" => "alternate_titles", "books_authors" => "alternate_names"}.freeze

        # What restored_value returns for a column it must leave alone.
        HELD = Object.new.freeze
        private_constant :HELD

        def self.call(snapshot:) = new(snapshot).call

        def initialize(snapshot)
          @snapshot = snapshot
          @before = snapshot.before.transform_values { |rows| rows.index_by { |row| row["id"] } }
          @after = snapshot.after.transform_values { |rows| rows.index_by { |row| row["id"] } }
          @report = {"moved_back" => {}, "reinserted" => {}, "deleted" => {}, "held_back" => []}
        end

        def call
          lock_rows
          @current = Services::Books::MergeSnapshots::Capture.by_ids(ids_by_table)
            .transform_values { |rows| rows.index_by { |row| row["id"] } }

          tables.reverse_each { |table| delete_created(table) }
          tables.each do |table|
            move_back(table)
            reinsert(table)
          end
          recompute_derived
          @report
        end

        private

        def tables
          @tables ||= begin
            scoped = (Services::Books::MergeSnapshots::Scopes.source(@snapshot.item_type) +
              Services::Books::MergeSnapshots::Scopes.survivor(@snapshot.item_type)).map(&:table).uniq
            listed = (@before.keys | @after.keys)
            (scoped & listed) + (listed - scoped)
          end
        end

        def ids_by_table
          tables.index_with { |table| rows(@before, table).keys | rows(@after, table).keys }
        end

        # Every row the walk may compare and write is locked before it is read, so a writer
        # committing during the undo either lands first (and is seen as a change) or waits
        # until the undo commits. Same table order and ascending ids every time, so two undos
        # cannot deadlock each other. Rows that do not exist simply take no lock.
        def lock_rows
          ids_by_table.each do |table, ids|
            next if ids.empty?

            connection.select_values(
              ActiveRecord::Base.sanitize_sql_array(["SELECT id FROM #{quote_table(table)} WHERE id IN (?) ORDER BY id FOR UPDATE", ids]),
              "UndoMerge"
            )
          end
        end

        def rows(side, table) = side.fetch(table, {})

        def current(table, id) = rows(@current, table)[id]

        # A only: the merge created it.
        def delete_created(table)
          (rows(@after, table).keys - rows(@before, table).keys).sort.reverse_each do |id|
            now = current(table, id)
            next unless now

            if comparable(table, rows(@after, table)[id]).all? { |column, value| now[column] == value }
              write(table, id, now, nil) { delete_row(table, id) } && count("deleted", table)
            else
              hold(table, id, nil, "changed_since", now, nil)
            end
          end
        end

        # B and A: a survivor row the merge changed, or a source row it moved.
        def move_back(table)
          (rows(@before, table).keys & rows(@after, table).keys).sort.each do |id|
            before = rows(@before, table)[id]
            after = rows(@after, table)[id]
            now = current(table, id)
            changed = comparable(table, before).keys.select { |column| after.key?(column) && before[column] != after[column] }
            next if changed.empty?
            next hold(table, id, nil, "gone", nil, before) unless now

            values = changed.each_with_object({}) do |column, restore|
              value = restored_value(table, column, before[column], after[column], now[column])
              if value.equal?(HELD)
                hold(table, id, column, "changed_since", now[column], before[column])
              elsif value != now[column]
                restore[column] = value
              end
            end
            next if values.empty?

            write(table, id, now, values) { update_row(table, id, values) } && count("moved_back", table)
          end
        end

        def restored_value(table, column, before, after, now)
          return before if now == after || now == before
          return HELD unless ARRAY_COLUMNS[table] == column && [before, after, now].all?(Array)

          now - (after - before)
        end

        # B only: the merge (or the cascade under the source's destroy) deleted it.
        def reinsert(table)
          (rows(@before, table).keys - rows(@after, table).keys).sort.each do |id|
            before = rows(@before, table)[id]
            next if survivor_redirect?(table, before)

            now = current(table, id)
            next hold(table, id, nil, "unique_clash", now, before) if now

            write(table, id, nil, before) { insert_row(table, before) } && count("reinserted", table)
          end
        end

        # The merge deletes any redirect from the survivor (it is alive), and putting
        # one back would send its readers away from a living record.
        def survivor_redirect?(table, row)
          table == "record_redirects" && row["item_type"] == @snapshot.item_type && row["from_id"] == @snapshot.target_id
        end

        def comparable(table, row) = row.except("id", *TIMESTAMPS, *DERIVED.fetch(table, []))

        # Authors only: the source and the survivor are the only author rows the walk
        # can have written. Rebuilt the way the model's before_validation does.
        def recompute_derived
          return unless @snapshot.item_type == "Books::Author"

          ::Books::Author.where(id: [@snapshot.source_id, @snapshot.target_id]).find_each do |author|
            keys = ::Services::Text::PersonNameKey.all([author.name, *Array(author.alternate_names)])
            author.update_column(:name_keys, keys) if keys != author.name_keys
          end
        end

        # Runs one write in a savepoint. True when it went through; a refused write is
        # rolled back alone and held back.
        def write(table, id, now, would_restore)
          ActiveRecord::Base.transaction(requires_new: true) { yield }
          true
        rescue ActiveRecord::RecordNotUnique
          hold(table, id, nil, "unique_clash", now, would_restore)
          false
        rescue ActiveRecord::InvalidForeignKey
          hold(table, id, nil, (now && would_restore.nil?) ? "changed_since" : "gone", now, would_restore)
          false
        end

        def insert_row(table, row)
          columns = row.keys & columns_of(table)
          selected = columns.map { |column| (column == "updated_at") ? "now()" : "r.#{quote_column(column)}" }
          execute(
            "INSERT INTO #{quote_table(table)} (#{columns.map { |column| quote_column(column) }.join(", ")}) " \
            "SELECT #{selected.join(", ")} FROM jsonb_populate_record(NULL::#{quote_table(table)}, $1::jsonb) r",
            row.slice(*columns)
          )
        end

        def update_row(table, id, values)
          assignments = (values.keys & columns_of(table)).map { |column| "#{quote_column(column)} = r.#{quote_column(column)}" }
          assignments << "#{quote_column("updated_at")} = now()" if columns_of(table).include?("updated_at")
          execute(
            "UPDATE #{quote_table(table)} AS t SET #{assignments.join(", ")} " \
            "FROM jsonb_populate_record(NULL::#{quote_table(table)}, $1::jsonb) r WHERE t.id = r.id",
            values.merge("id" => id)
          )
        end

        def delete_row(table, id)
          connection.exec_delete("DELETE FROM #{quote_table(table)} WHERE id = $1", "UndoMerge", [bind("id", id)])
        end

        def execute(sql, row)
          connection.exec_query(sql, "UndoMerge", [bind("row", row.to_json)])
        end

        def bind(name, value)
          ActiveRecord::Relation::QueryAttribute.new(name, value, ActiveRecord::Type::Value.new)
        end

        def hold(table, id, column, reason, now, would_restore)
          @report["held_back"] << {
            "table" => table, "id" => id, "column" => column, "reason" => reason,
            "current" => now, "would_restore" => would_restore
          }
        end

        def count(kind, table)
          @report[kind][table] = @report[kind].fetch(table, 0) + 1
        end

        def columns_of(table)
          (@columns ||= {})[table] ||= connection.columns(table).map(&:name)
        end

        def quote_table(table) = connection.quote_table_name(table)

        def quote_column(column) = connection.quote_column_name(column)

        def connection = ActiveRecord::Base.connection
      end
    end
  end
end
