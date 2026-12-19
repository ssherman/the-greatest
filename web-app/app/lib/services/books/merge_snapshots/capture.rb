# frozen_string_literal: true

module Services
  module Books
    module MergeSnapshots
      # Reads rows for a merge snapshot. Postgres serialises each row (to_jsonb), so every
      # column type, jsonb and arrays included, comes back as JSON and goes back in through
      # jsonb_populate_record without a Ruby round trip.
      class Capture
        # Rows reached by `entries` for the record (id, item type), as
        # {table => [row hash, ...]} ordered by id. A row several entries reach is
        # listed once; tables with no rows are left out.
        def self.rows(entries, id:, type:)
          entries.group_by(&:table).each_with_object({}) do |(table, table_entries), captured|
            found = table_entries.flat_map { |entry| select_rows(table, condition(entry), id: id, type: type) }
            found = found.uniq { |row| row["id"] }.sort_by { |row| row["id"] }
            captured[table] = found if found.any?
          end
        end

        # {table => [ids]} to {table => [row hash, ...]}, the same shape as rows.
        def self.by_ids(ids_by_table)
          ids_by_table.each_with_object({}) do |(table, ids), captured|
            next if ids.blank?

            found = select_rows(table, "t.id IN (:ids)", ids: ids)
            captured[table] = found if found.any?
          end
        end

        def self.condition(entry)
          return entry.sql if entry.sql

          column = connection.quote_column_name(entry.column)
          sql = "t.#{column} = :id"
          sql += " AND t.#{connection.quote_column_name(entry.type_column)} = :type" if entry.type_column
          sql
        end

        def self.select_rows(table, condition, **binds)
          sql = "SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.id), '[]'::jsonb) " \
            "FROM #{connection.quote_table_name(table)} t WHERE #{condition}"
          json = connection.select_value(ActiveRecord::Base.sanitize_sql_array([sql, binds]))
          json.is_a?(String) ? JSON.parse(json) : json
        end

        def self.connection = ActiveRecord::Base.connection

        private_class_method :condition, :select_rows, :connection
      end
    end
  end
end
