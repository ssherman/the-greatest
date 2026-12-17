# frozen_string_literal: true

module Services
  module Books
    module AuthorDuplicates
      # Which books Goodreads treats as one work. A book's work is its page's best_book_id, or its own
      # Goodreads id when there is no page or the page names no best book (it then names no other
      # work). So a book holding another page's best_book_id joins that work. Only works of two books
      # or more are returned.
      module GoodreadsWorks
        module_function

        # {best_book_id => [book_id, ...]}
        def by_work(book_ids)
          return {} if book_ids.empty?

          held = held_ids(book_ids)
          pages = ::Books::GoodreadsPage.where(goodreads_book_id: held.map(&:last).uniq).pluck(:goodreads_book_id, :best_book_id).to_h

          works = Hash.new { |hash, key| hash[key] = Set.new }
          held.each { |book_id, goodreads_id| works[pages[goodreads_id] || goodreads_id] << book_id }
          works.select { |_, ids| ids.size > 1 }.transform_values { |ids| ids.to_a.sort }
        end

        # [[book_id, book_id]] for every two books of one work with no author in common, over the whole
        # catalogue. Provisional and being-rebuilt books are left out (Snapshot's filter), and so are pairs
        # whose titles name different kinds of book (DerivativeWork). It reads a work the way by_work
        # does. Done in SQL because there are about 160,000 Goodreads ids; the number is cast only after
        # the pattern check, in a CASE, so no stray value reaches the cast.
        def pairs_without_shared_author
          rows = ::ApplicationRecord.connection.select_rows(<<~SQL.squish)
            WITH held AS MATERIALIZED (
              SELECT i.identifiable_id AS book_id,
                CASE WHEN i.value ~ '^\s*[0-9]{1,18}\s*$' THEN btrim(i.value, E' \t\r\n\f\v')::bigint END AS goodreads_id
              FROM identifiers i
              JOIN books_books b ON b.id = i.identifiable_id AND NOT b.provisional
                AND b.id NOT IN (#{Services::DuplicateCandidates::BeingRebuilt.book_ids_relation.to_sql})
              WHERE i.identifiable_type = 'Books::Book' AND i.identifier_type = #{::Identifier.identifier_types.fetch("books_work_goodreads_id")}
            ), works AS MATERIALIZED (
              SELECT DISTINCT h.book_id, COALESCE(p.best_book_id, h.goodreads_id) AS work_id
              FROM held h LEFT JOIN books_goodreads_pages p ON p.goodreads_book_id = h.goodreads_id
              WHERE h.goodreads_id IS NOT NULL
            )
            SELECT DISTINCT x.book_id, y.book_id, a.title, a.subtitle, b.title, b.subtitle
            FROM works x JOIN works y ON y.work_id = x.work_id AND y.book_id > x.book_id
            JOIN books_books a ON a.id = x.book_id
            JOIN books_books b ON b.id = y.book_id
            WHERE NOT EXISTS (SELECT 1 FROM books_book_authors xa JOIN books_book_authors ya ON ya.author_id = xa.author_id
              WHERE xa.book_id = x.book_id AND ya.book_id = y.book_id)
          SQL
          rows.reject { |_, _, title_a, subtitle_a, title_b, subtitle_b|
            ::DataImporters::Books::Book::DerivativeWork.differ?([title_a, subtitle_a].compact_blank.join(": "), [title_b, subtitle_b].compact_blank.join(": "))
          }.map { |a, b,| [a, b] }
        end

        # [[book_id, goodreads_id]] for the ids that are whole numbers.
        def held_ids(book_ids)
          ::Identifier.where(identifiable_type: "Books::Book", identifiable_id: book_ids, identifier_type: :books_work_goodreads_id)
            .pluck(:identifiable_id, :value)
            .filter_map { |book_id, value| [book_id, Integer(value.strip, 10)] if value.to_s.strip.match?(/\A\d{1,18}\z/) }
        end
        private_class_method :held_ids
      end
    end
  end
end
