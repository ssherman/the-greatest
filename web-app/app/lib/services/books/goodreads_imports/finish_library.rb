# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # What an import does once, at the end of its writing, after WriteLibrary
      # has saved every settled book (as many calls as it took). Three things
      # only the whole import can do:
      #
      # - Rows on an edition nothing ever settled are set aside as unchecked.
      # - The items this import wrote are put in shelf order. WriteLibrary
      #   appends them in the order the books settled, which is not the order
      #   of the shelf. For each list, the items written since the last time
      #   (ids above `ordered_item_id`) are sorted by ShelfAsks.insert_key, the
      #   key WriteLibrary sorts one call's inserts by, and are handed the
      #   positions those same items already hold, in that order. Nothing else
      #   moves, so a book the member added meanwhile keeps its place, and the
      #   list ends as one single save would have left it.
      # - Review averages are recalculated, once per book whose review this
      #   import recorded. WriteLibrary does it per call; this repairs a call
      #   that was cut off before it got there.
      #
      # A list the member rearranged since is left alone. Items are inserted
      # in order, so while nobody touched the list, positions follow ids: every
      # older item comes before ours, and ours come in id order, whoever else
      # added items between. Anything else (one of ours moved up, an older
      # item moved below ours, an item removed and put back, which gets a new
      # id) means the member has been at it, and what the member did wins.
      #
      # Runs under the import's lock and then the user's row lock, in the
      # order WriteLibrary and Revert take them. It never touches the import's
      # updated_at, and runs every read uncached: a job runs inside the query
      # cache, which another session's commit does not clear.
      class FinishLibrary
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        # The columns the order needs of a row. An import can hold tens of
        # thousands of rows, with large `raw` and `review_body`.
        ROW_COLUMNS = %w[id row_number exclusive_shelf shelves shelf_positions applied].freeze
        LAST = [1, 0, 0].freeze
        UNMATCHED_ERROR = "could not be matched to a book"

        def self.call(import:)
          new(import: import).call
        end

        def initialize(import:)
          @import = import
          @user = import.user
          @reordered = 0
          @review_book_ids = []
        end

        def call
          ActiveRecord::Base.uncached {
            ActiveRecord::Base.transaction do
              # Checked under the lock, on the reloaded row, as WriteLibrary
              # does and for its reasons: FOR NO KEY UPDATE, then the user.
              @import.lock!("FOR NO KEY UPDATE")
              next unless @import.writing? && !@import.review_rejected?

              @user.lock!
              settle_unchecked_rows
              put_in_shelf_order
            end
          }
          @review_book_ids.each { |book_id| ::Services::Reviews::SummaryRecalculator.recalculate("Books::Book", book_id) }
          Result.new(success?: true, data: {lists: @reordered, books: @review_book_ids.size}, errors: [])
        end

        private

        # An edition the resolver never settled leaves its rows unchecked
        # (nothing confirmed the book), with the resolver's error. A row whose
        # matching failed is set aside by ResolveImport on its last try, so the
        # rows that still get here are ones whose book vanished after the
        # resolver settled them; one that did fail to match (match_failures)
        # still says so, never that Goodreads could not be reached. A parked
        # edition's rows are WriteLibrary's, and one still waiting on Goodreads
        # is left alone.
        def settle_unchecked_rows
          unsettled = @import.rows.pending.joins(:goodreads_edition).where(books_goodreads_editions: {book_id: nil})
            .where("books_goodreads_editions.resolution IS NULL OR books_goodreads_editions.resolution <> ?",
              ::Books::GoodreadsEdition.resolutions.fetch(:parked))
          unsettled.includes(:goodreads_edition).find_each do |row|
            next if row.goodreads_edition.verification_pending?

            detail = row.match_failures.positive? ? ResolveImport::MATCH_DETAIL : NoUsableAnswer::DETAIL
            row.update!(outcome: :unchecked, outcome_detail: detail, error: row.error.presence || UNMATCHED_ERROR)
          end
        end

        def put_in_shelf_order
          rows = saved_rows
          @review_book_ids = ::Books::Book.where(id: rows.select { |row| (row.applied || {})["review_id"].present? }.filter_map(&:settled_book_id).uniq)
            .order(:id).pluck(:id)

          written = rows.flat_map { |row| (row.applied || {})["list_item_ids"] || [] }
          return if written.empty?

          boundary = @import.ordered_item_id.to_i
          new_ids = written.select { |id| id > boundary }.uniq
          reorder(rows, new_ids) if new_ids.any?
          # Also when a list was left alone: the next call has no better claim
          # on those items than this one had.
          @import.update_columns(ordered_item_id: [boundary, written.max].max)
        end

        # The rows that were saved (applied, or skipped when they wrote
        # nothing), each with the book its edition has now, so two books merged
        # meanwhile come together.
        def saved_rows
          @import.rows.where(outcome: [:applied, :skipped]).joins(:goodreads_edition)
            .select(*ROW_COLUMNS.map { |column| "books_goodreads_import_rows.#{column}" }, "books_goodreads_editions.book_id AS settled_book_id")
            .to_a
        end

        def reorder(rows, new_ids)
          @lists = ::Books::UserList.where(user: @user).to_a
          items = ::UserListItem.where(id: new_ids, user_list_id: @lists.map(&:id)).pluck(:id, :user_list_id, :listable_id)
          return if items.empty?

          positions = ::UserListItem.where(user_list_id: items.map(&:second).uniq).pluck(:user_list_id, :id, :position)
            .group_by(&:first)
          @rows_by_book = rows.select(&:settled_book_id).group_by(&:settled_book_id)
          @asks = {}
          @shelf_lists = @import.shelf_lists || {}
          moved = []
          items.group_by(&:second).each do |list_id, list_items|
            all = positions.fetch(list_id).map { |_list, id, position| [id, position] }
            next unless untouched?(all, list_items.map(&:first).min)

            moved.concat(order_list(list_id, list_items, all))
          end
          return if moved.empty?

          write_positions(moved)
          lists = moved.map(&:first).uniq
          ::UserList.where(id: lists).touch_all
          @reordered = lists.size
        end

        # With `first` the lowest of our new ids on the list: every item with a
        # lower id comes before all the others, and the others are in id order.
        def untouched?(items, first)
          seen_other = false
          last = nil
          items.sort_by { |id, position| [position, id] }.each do |id, _position|
            if id < first
              return false if seen_other
            else
              seen_other = true
              return false if last && id < last

              last = id
            end
          end
          true
        end

        # The positions our items hold, handed out in shelf order: [list id,
        # item id, position] for each item that moves.
        def order_list(list_id, list_items, all)
          held = all.to_h
          sorted = list_items.sort_by { |id, _list, book_id| order_key(list_id, book_id, id) }
          slots = list_items.map { |id, _list, _book| held.fetch(id) }.sort
          sorted.zip(slots).filter_map { |(id, _list, _book), position| [list_id, id, position] unless held.fetch(id) == position }
        end

        # Where an item goes among ours: by the asks of every row of its book
        # that lead to its list, as WriteLibrary inserts them. An item whose
        # rows cannot be found any more goes last, by id.
        def order_key(list_id, book_id, item_id)
          asks = asks_for(book_id).select { |ask| list_of(ask.key)&.id == list_id }
          return LAST + [item_id] if asks.empty?

          [0, *ShelfAsks.insert_key(asks.reduce { |first, second| ShelfAsks.combine(first, second) }), item_id]
        end

        def asks_for(book_id)
          @asks[book_id] ||= ShelfAsks.asks(@rows_by_book.fetch(book_id, [])).values
        end

        # The list a shelf key leads to: a default list by type, any other by
        # the id the import recorded (nil when the member deleted that list),
        # or by name for an import written before ids were recorded.
        def list_of(key)
          @lists_of ||= {}
          return @lists_of[key] if @lists_of.key?(key)

          @lists_of[key] = if key.is_a?(Symbol)
            type = ShelfAsks::DEFAULT_SHELVES[key.to_s]
            @lists.find { |list| list.default? && list.list_type.to_sym == type }
          elsif (entry = @shelf_lists[key])
            @lists.find { |list| list.id == entry["id"] }
          else
            @lists.find { |list| list.custom? && list.name.downcase.squish == key }
          end
        end

        def write_positions(moved)
          values = moved.map { |_list, id, position| "(#{Integer(id)}, #{Integer(position)})" }.join(", ")
          ::UserListItem.connection.execute(<<~SQL.squish)
            UPDATE user_list_items SET position = moved.position
            FROM (VALUES #{values}) AS moved(id, position)
            WHERE user_list_items.id = moved.id
          SQL
        end
      end
    end
  end
end
