# frozen_string_literal: true

module Services
  module Books
    module AuthorDuplicates
      # What an author's duplicate check looks at, as numbers that can be compared later: a key per
      # title, subtitle and alternate title of each of its books, and the ids of the other author
      # records sharing one of its name keys. DueAuthors compares the live catalogue with these.
      #
      # The pieces both sides must agree on live here, once: the hash, the book filter and the pair
      # rule. Snapshot runs per check, so it filters by the given ids before it aggregates.
      class Snapshot
        Seen = Data.define(:book_keys, :author_ids)

        # A book id and one of its (lowercased) forms, as a bigint. Changing only the case of a title
        # leaves it alone; changing the title changes exactly that form's key.
        BOOK_KEY_SQL = "('x' || left(md5(b.id || ':' || lower(f.form)), 16))::bit(64)::bigint"

        # Whether a pair was already ruled out. Expects aliases x and y, each with an author_id.
        NOT_DISMISSED_SQL = <<~SQL.squish
          NOT EXISTS (SELECT 1 FROM duplicate_candidates d
            WHERE d.item_type = 'Books::Author' AND d.status = %<not_duplicate>d
              AND d.item_a_id = LEAST(x.author_id, y.author_id) AND d.item_b_id = GREATEST(x.author_id, y.author_id))
        SQL

        # Books that count, as a condition on a books_books row aliased b: not provisional and not being
        # rebuilt. The subquery leaves out NULL ids, because one NULL makes NOT IN match no book at all.
        def self.counted_books_sql
          "NOT b.provisional AND b.id NOT IN (SELECT r.id FROM (#{Services::DuplicateCandidates::BeingRebuilt.book_ids_relation.to_sql}) r(id) WHERE r.id IS NOT NULL)"
        end

        # The authors' books that count: not provisional, not being rebuilt, one row per form of each.
        # `author_filter` is a SQL condition on ba.author_id, or nil for every author.
        def self.held_sql(author_filter = nil)
          <<~SQL.squish
            SELECT ba.author_id, count(DISTINCT b.id) AS books, array_agg(DISTINCT #{BOOK_KEY_SQL}) AS book_keys
            FROM books_book_authors ba
            JOIN books_books b ON b.id = ba.book_id AND #{counted_books_sql}
            CROSS JOIN LATERAL (SELECT b.title AS form UNION ALL SELECT b.subtitle UNION ALL SELECT unnest(b.alternate_titles)) f
            WHERE f.form <> '' #{"AND #{author_filter}" if author_filter}
            GROUP BY ba.author_id
          SQL
        end

        def self.not_dismissed_sql
          format(NOT_DISMISSED_SQL, not_duplicate: ::DuplicateCandidate.statuses.fetch("not_duplicate"))
        end

        # {author_id => Seen} with an entry for every id asked for.
        def self.call(author_ids)
          ids = Array(author_ids).map(&:to_i).uniq
          return {} if ids.empty?

          result = ids.index_with { Seen.new(book_keys: [], author_ids: []) }
          book_keys(ids).each { |id, keys| result[id] = result[id].with(book_keys: keys) }
          sharers(ids).each { |id, others| result[id] = result[id].with(author_ids: others) }
          result
        end

        def self.book_keys(ids)
          rows = connection.select_rows("SELECT author_id, book_keys FROM (#{held_sql("ba.author_id IN (#{ids.join(",")})")}) held")
          rows.to_h { |id, keys| [id.to_i, parse_array(keys)] }
        end
        private_class_method :book_keys

        # The other records sharing a name key or a stored latin_key, matched only against the keys
        # of the authors asked for, so the catalogue is not scanned.
        def self.sharers(ids)
          list = ids.join(",")
          rows = connection.select_rows(<<~SQL.squish)
            WITH xk AS (
              SELECT id AS author_id, unnest(name_keys) AS key FROM books_authors WHERE id IN (#{list})
              UNION SELECT author_id, latin_key FROM books_author_duplicate_checks WHERE author_id IN (#{list}) AND latin_key IS NOT NULL
            ), yk AS (
              SELECT id AS author_id, unnest(name_keys) AS key FROM books_authors
                WHERE name_keys && ARRAY(SELECT key FROM xk)::varchar[]
              UNION SELECT author_id, latin_key FROM books_author_duplicate_checks WHERE latin_key IN (SELECT key FROM xk)
            )
            SELECT x.author_id, array_agg(DISTINCT y.author_id)
            FROM xk x JOIN yk y ON y.key = x.key AND y.author_id <> x.author_id
            WHERE #{not_dismissed_sql}
            GROUP BY x.author_id
          SQL
          rows.to_h { |id, others| [id.to_i, parse_array(others)] }
        end
        private_class_method :sharers

        def self.parse_array(value)
          return value if value.is_a?(Array)

          value.to_s.delete("{}").split(",").map(&:to_i)
        end
        private_class_method :parse_array

        def self.connection = ::ApplicationRecord.connection
        private_class_method :connection
      end
    end
  end
end
