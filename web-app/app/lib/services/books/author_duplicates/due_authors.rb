# frozen_string_literal: true

module Services
  module Books
    module AuthorDuplicates
      # Which authors need a duplicate check: those never checked who hold enough books to compare (or
      # whose name has no Latin letter, so a Latin spelling is worth asking for), and those whose books or
      # name-sharing records differ from what their last check saw. Losing a book or a sharer does not
      # make an author due.
      #
      # The query was timed on production with an empty and a full check table: 3.3 to 3.8 seconds for
      # 24,611 due authors. Keep its shape; the MATERIALIZED CTEs and the pair join are what make it that
      # fast (joining held on = ANY(ids) took 21 seconds).
      module DueAuthors
        # An author whose check was attempted more recently than this and did not finish is left out of
        # .ids, so one that keeps failing is not queued, and paid for, every five minutes.
        RETRY_AFTER = 6.hours

        module_function

        # Best first: ranked authors by rank, then authors with a ranked book, then the most books.
        def ids(limit:)
          select_values(<<~SQL.squish, limit: limit, retry_before: RETRY_AFTER.ago)
            #{with_due}
            SELECT d.author_id FROM due d
            LEFT JOIN ranked_items ar ON ar.item_type = 'Books::Author' AND ar.item_id = d.author_id
              AND ar.ranking_configuration_id = :author_config
            WHERE d.attempted_at IS NULL OR d.attempted_at <= :retry_before
            ORDER BY ar.rank NULLS LAST,
              EXISTS (SELECT 1 FROM books_book_authors ba
                JOIN ranked_items rb ON rb.item_type = 'Books::Book' AND rb.item_id = ba.book_id
                  AND rb.ranking_configuration_id = :book_config
                WHERE ba.author_id = d.author_id) DESC,
              d.books DESC, d.author_id
            LIMIT :limit
          SQL
        end

        # Everyone due, including authors held back by RETRY_AFTER.
        def count
          select_values("#{with_due} SELECT count(*) FROM due").first.to_i
        end

        def with_due
          <<~SQL.squish
            WITH keys AS (
              SELECT id AS author_id, unnest(name_keys) AS key FROM books_authors
              UNION SELECT author_id, latin_key FROM books_author_duplicate_checks WHERE latin_key IS NOT NULL
            ), pairs AS MATERIALIZED (
              SELECT DISTINCT x.author_id, y.author_id AS other_id
              FROM keys x JOIN keys y ON y.key = x.key AND y.author_id <> x.author_id
              WHERE #{Snapshot.not_dismissed_sql}
            ), sharers AS MATERIALIZED (
              SELECT author_id, array_agg(other_id) AS ids FROM pairs GROUP BY author_id
            ), held AS MATERIALIZED (
              #{Snapshot.held_sql}
            ), sharer_books AS (
              SELECT p.author_id, sum(h.books) AS books FROM pairs p JOIN held h ON h.author_id = p.other_id GROUP BY p.author_id
            ), due AS (
              SELECT h.author_id, h.books, c.attempted_at FROM held h
              JOIN books_authors a ON a.id = h.author_id
              LEFT JOIN sharers s ON s.author_id = h.author_id
              LEFT JOIN sharer_books sb ON sb.author_id = h.author_id
              LEFT JOIN books_author_duplicate_checks c ON c.author_id = h.author_id
              WHERE CASE WHEN c.author_id IS NULL
                THEN h.books + COALESCE(sb.books, 0) >= 2 OR a.name !~ '[A-Za-z]'
                ELSE NOT (h.book_keys <@ c.seen_book_keys) OR NOT (COALESCE(s.ids, '{}') <@ c.seen_author_ids) END
            )
          SQL
        end

        def select_values(sql, **binds)
          binds = {author_config: ::Books::Authors::RankingConfiguration.default_primary&.id,
                   book_config: ::Books::RankingConfiguration.default_primary&.id}.merge(binds)
          connection = ::ApplicationRecord.connection
          connection.select_values(::ApplicationRecord.sanitize_sql_array([sql, binds]))
        end
        private_class_method :select_values
      end
    end
  end
end
