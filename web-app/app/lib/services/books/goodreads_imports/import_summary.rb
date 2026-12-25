# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # What an import brought the member, for its summary page and the email.
      #
      # Worked out from the import's own rows, so an import from before this
      # page existed has one too, and deleting a book from a list later does
      # not change what the import is said to have done. A book counts once,
      # however many editions of it the file names, and it counts if the import
      # put it in the member's library or found it there already.
      #
      # Everything is counted in the database: a big import has tens of
      # thousands of rows, with the whole file row and the review on each.
      class ImportSummary
        # One list the file's shelves lead to. books: how many of the file's
        # books are on that shelf. added: how many of them the import put there,
        # of those still on the list; all of them when none of the file's books
        # was on a list before. new: the import made the list.
        ListCount = Struct.new(:list, :books, :added, :new, keyword_init: true)
        # A row nothing came of, and why, in the member's words.
        Missing = Struct.new(:title, :author, :reason, keyword_init: true)

        NO_PAGE = "Goodreads has no matching page for this book"
        NOT_CHECKED = "We couldn't check this book with Goodreads"
        UNREADABLE = "This row in the file was blank or damaged"
        NO_BOOK_ID = "This row has no Goodreads Book Id"
        MISSING_SHOWN = 100

        # A shelf's key as ShelfAsks writes it for a custom shelf, in SQL.
        KEY_SQL = "LOWER(BTRIM(REGEXP_REPLACE(REPLACE(asked.shelf, '-', ' '), '\\s+', ' ', 'g')))"

        def initialize(import)
          @import = import
        end

        def books_count = totals[0]

        def ratings_count = totals[1]

        def reviews_count = totals[2]

        # Books that were on the member's lists before: the import wrote
        # nothing for them.
        def already_count = books_count - totals[3]

        # Shelves the file puts its books on, whether or not the list is still
        # there.
        def lists_count = shelf_counts.size

        # The lists that still exist, biggest first.
        def lists
          @lists ||= shelf_counts.keys.group_by { |default, key| list_for(default, key) }.except(nil).map { |list, shelves|
            # Two shelves lead to one list when the member renamed one; a book
            # on both is still one book.
            books = shelves.one? ? shelf_counts.fetch(shelves.first) : books_on(shelves)
            ListCount.new(list: list, books: books, added: already_count.zero? ? books : added.fetch(list.id, 0),
              new: shelves.any? { |default, key| new_list?(default, key) })
          }.sort_by { |count| [-count.books, count.list.name] }
        end

        # In the file's order, which is the order the books were added on
        # Goodreads, newest first.
        def books
          first_rows = saved.group("books_goodreads_editions.book_id")
            .select("books_goodreads_editions.book_id, MIN(books_goodreads_import_rows.row_number) AS first_row")
          ::Books::Book.joins("INNER JOIN (#{first_rows.to_sql}) imported ON imported.book_id = books_books.id")
            .order(Arel.sql("imported.first_row")).preload(*ImportProgress::CARD_PRELOAD)
        end

        def missing_count
          @missing_count ||= missing_rows.count
        end

        def missing(limit = MISSING_SHOWN)
          missing_rows.order(:row_number).limit(limit)
            .pluck(:row_number, :outcome, :goodreads_edition_id, :error, Arel.sql("raw->>'Title'"), Arel.sql("raw->>'Author'"))
            .map do |number, outcome, edition_id, error, title, author|
              Missing.new(title: title.presence || "Row #{number}", author: author.presence, reason: reason(outcome, edition_id, error))
            end
        end

        private

        # Rows whose book is in the member's library, by the book their edition
        # has now.
        def saved
          @import.rows.where(outcome: [:applied, :skipped]).joins(:goodreads_edition)
            .where.not(books_goodreads_editions: {book_id: nil})
        end

        def totals
          @totals ||= begin
            book = "COUNT(DISTINCT books_goodreads_editions.book_id)"
            rows = "books_goodreads_import_rows"
            applied = ::Books::GoodreadsImportRow.outcomes.fetch(:applied)
            saved.pick(Arel.sql(book), Arel.sql("#{book} FILTER (WHERE #{rows}.rating > 0)"),
              Arel.sql("#{book} FILTER (WHERE BTRIM(#{rows}.review_body) <> '')"),
              Arel.sql("#{book} FILTER (WHERE #{rows}.outcome = #{applied})"))
          end
        end

        # {[default shelf?, shelf key] => books}
        def shelf_counts
          @shelf_counts ||= connection.select_rows("SELECT default_shelf, key, COUNT(DISTINCT book_id) FROM (#{asked_sql}) asks GROUP BY 1, 2")
            .to_h { |default, key, books| [[default, key], books] }
        end

        def books_on(shelves)
          pairs = shelves.map { |default, key| "(#{connection.quote(default)}, #{connection.quote(key)})" }.join(", ")
          connection.select_value("SELECT COUNT(DISTINCT book_id) FROM (#{asked_sql}) asks WHERE (default_shelf, key) IN (#{pairs})")
        end

        # Every book with each shelf it is on, by the rules of ShelfAsks: the
        # three default shelves count only as the exclusive shelf, a read book
        # is not also being read, and any other shelf goes by its name with
        # hyphens as spaces.
        def asked_sql
          defaults = ShelfAsks::DEFAULT_SHELVES.keys.map { |shelf| connection.quote(shelf) }.join(", ")
          rows = saved.select("books_goodreads_editions.book_id", "books_goodreads_import_rows.shelves",
            "books_goodreads_import_rows.exclusive_shelf")
          <<~SQL.squish
            WITH saved AS (#{rows.to_sql}),
            asked AS (
              SELECT book_id, exclusive_shelf AS shelf FROM saved WHERE exclusive_shelf <> ''
              UNION
              SELECT book_id, named.shelf FROM saved CROSS JOIN LATERAL UNNEST(shelves) AS named(shelf)
              WHERE named.shelf NOT IN (#{defaults})
            )
            SELECT asked.book_id, asked.shelf IN (#{defaults}) AS default_shelf,
              CASE WHEN asked.shelf IN (#{defaults}) THEN asked.shelf ELSE #{KEY_SQL} END AS key
            FROM asked
            WHERE #{KEY_SQL} <> ''
              AND NOT (asked.shelf = 'currently-reading' AND asked.book_id IN (SELECT book_id FROM saved WHERE exclusive_shelf = 'read'))
          SQL
        end

        def list_for(default, key)
          return user_lists.find { |list| list.default? && list.list_type.to_sym == ShelfAsks::DEFAULT_SHELVES.fetch(key) } if default

          entry = @import.shelf_lists[key]
          return user_lists.find { |list| list.id == entry["id"] } if entry

          user_lists.find { |list| list.custom? && list.name.downcase.squish == key }
        end

        def new_list?(default, key)
          !default && @import.shelf_lists.dig(key, "created") == true
        end

        def user_lists
          @user_lists ||= ::Books::UserList.where(user_id: @import.user_id).to_a
        end

        def added
          @added ||= begin
            ids = @import.rows.where("applied ? 'list_item_ids'")
              .select("JSONB_ARRAY_ELEMENTS_TEXT(applied -> 'list_item_ids')::bigint")
            ::UserListItem.where("user_list_items.id IN (#{ids.to_sql})").group(:user_list_id).count
          end
        end

        def missing_rows
          @import.rows.where(outcome: [:parked, :unchecked, :failed])
        end

        # Older imports also called a book that could not be matched failed; a
        # row that could not be read never got an edition. A row with several
        # faults has them all in its error, so an exact match means the id is
        # all it lacks.
        def reason(outcome, edition_id, error)
          return NO_PAGE if outcome == "parked"
          return NOT_CHECKED if outcome == "unchecked" || edition_id

          (error == ::Books::Goodreads::ExportRow::NO_BOOK_ID) ? NO_BOOK_ID : UNREADABLE
        end

        def connection = ::Books::GoodreadsImportRow.connection
      end
    end
  end
end
