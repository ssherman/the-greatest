# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # What the member sees while an import runs: how far it is, and the books
      # it saved last. Read-only, and cheap enough to ask for every few
      # seconds: it counts in the database and never loads the import's rows.
      #
      # It counts rows of the file, not books: the number of rows is known at
      # the upload, and every row ends with an answer, so the bar has its scale
      # from the start and always reaches the end.
      class ImportProgress
        NEWEST = 12
        # What Books::CardComponent reads of a book.
        CARD_PRELOAD = [:buy_links, {book_authors: :author}, {primary_image: {file_attachment: :blob}}].freeze
        NOTE = "This can take a while. You can close this page and we'll keep going. Books go onto your lists as we find them."

        def initialize(import)
          @import = import
        end

        def total = [@import.total, counts.values.sum].max

        # Rows with an answer: saved, or given up on.
        def done = counts.values.sum - counts.fetch("pending", 0)

        # Rounded down, so 100 means done.
        def percent
          total.zero? ? 0 : done * 100 / total
        end

        # Only Goodreads' answers are missing, which can take days.
        def waiting_on_goodreads?
          @import.verifying? && waiting.positive? && !@import.rows.awaiting_match.exists?
        end

        def note
          return NOTE unless waiting_on_goodreads?

          still = (waiting == 1) ? "is still" : "are still"
          saved = ImportSummary.new(@import).books_count
          checked = "being checked with Goodreads, which can take a day or more when it's busy."
          return "#{books(waiting)} #{still} #{checked}" if saved.zero?

          "#{books(saved)} #{(saved == 1) ? "is" : "are"} on your lists. #{waiting} #{still} #{checked}"
        end

        # The books this import put on a list or reviewed last, each once.
        def newest_books(limit = NEWEST)
          ids = @import.rows.applied.joins(:goodreads_edition).where.not(books_goodreads_editions: {book_id: nil})
            .group("books_goodreads_editions.book_id")
            .order(Arel.sql("MAX(books_goodreads_import_rows.updated_at) DESC, MIN(books_goodreads_import_rows.row_number)"))
            .limit(limit).pluck("books_goodreads_editions.book_id")
          ::Books::Book.where(id: ids).preload(*CARD_PRELOAD).index_by(&:id).values_at(*ids).compact
        end

        private

        def counts
          @counts ||= @import.rows.group(:outcome).count
        end

        def waiting
          @waiting ||= @import.rows.awaiting_goodreads.count
        end

        def books(count) = "#{count} #{(count == 1) ? "book" : "books"}"
      end
    end
  end
end
