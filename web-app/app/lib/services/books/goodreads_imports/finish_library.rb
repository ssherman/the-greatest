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
      # A list the member rearranged since is left alone. MoveItem is the only
      # thing that rearranges a list, and it sets the list's manually_ordered.
      # WriteLibrary records that flag the first time the import writes to a
      # list (`list_orders`): where it was false then, the list was rearranged
      # only if it is true now. Where it was true already, or nothing was
      # recorded (an import that began before the record), the flag cannot say,
      # and the ids do: items are inserted in order, so while nobody touched
      # the list every item with a lower id than ours comes before all the
      # others, and the others are in id order, whoever added items between.
      # An item removed and put back with RestoreItem is no reorder (it keeps
      # its place and resets the flag itself), and is not one of ours any more.
      # That holds where the flag decides. On a list that was hand-ordered
      # before the import the ids decide, and a restored item has a new id, so
      # that list is left as it is (the member's order wins, and the import's
      # items may not be in shelf order there).
      # What the member did wins. The record is cleared when the import is
      # done, so an import run again records afresh.
      #
      # Runs under the import's lock and then the user's row lock, in the
      # order WriteLibrary and Revert take them (WriteLibrary also locks its
      # books between the two; this locks none, since it writes positions and
      # the import only, and a merge that lands meanwhile moves items with
      # their positions). It never touches the import's updated_at, and runs
      # every read uncached: a job runs inside the query cache, which another
      # session's commit does not clear.
      class FinishLibrary
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        # The columns the order needs of a row. An import can hold tens of
        # thousands of rows, with large `raw` and `review_body`.
        ROW_COLUMNS = %w[id row_number exclusive_shelf shelves shelf_positions applied error].freeze
        LAST = [1, 0, 0].freeze
        LOCK_TRIES = 8
        LOCK_RETRY_SECONDS = 0.25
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

        # `finished` is false when a row settled since the last WriteLibrary
        # (an edition got its book, or was parked): nothing is changed then,
        # and the caller writes again and comes back. An import that is not
        # writing, or is rejected, has nothing for this to do: finished.
        def call
          finished = true
          ActiveRecord::Base.uncached {
            ActiveRecord::Base.transaction do
              # Checked under the lock, on the reloaded row, as WriteLibrary
              # does and for its reasons: FOR NO KEY UPDATE, then the user.
              @import.lock!("FOR NO KEY UPDATE")
              next unless @import.writing? && !@import.review_rejected?

              @user.lock!
              if unsaved_rows?
                finished = false
                next
              end

              settle_unchecked_rows
              # An edition can get its book (or be parked) between the check
              # above and the end of settling the unchecked rows; its row is
              # then one WriteLibrary has yet to write. Everything done here
              # is taken back, and the caller saves again and comes back.
              if unsaved_rows?
                finished = false
                raise ActiveRecord::Rollback
              end

              put_in_shelf_order
              @import.update_columns(list_orders: {}) if @import.list_orders.present?
            end
          }
          @review_book_ids.each { |book_id| ::Services::Reviews::SummaryRecalculator.recalculate("Books::Book", book_id) }
          Result.new(success?: true, data: {finished: finished, lists: @reordered, books: @review_book_ids.size}, errors: [])
        end

        private

        # A pending row WriteLibrary would still write: its edition has a book
        # now, or is parked and no longer waiting on Goodreads.
        def unsaved_rows?
          @import.rows.pending.joins(:goodreads_edition).where(
            "books_goodreads_editions.book_id IS NOT NULL OR (books_goodreads_editions.resolution = ? AND books_goodreads_editions.verification <> ?)",
            ::Books::GoodreadsEdition.resolutions.fetch(:parked), ::Books::GoodreadsEdition.verifications.fetch(:pending)
          ).exists?
        end

        # An edition the resolver never settled leaves its rows unchecked
        # (nothing confirmed the book), with the resolver's error. A row whose
        # matching failed is set aside by ResolveImport on its last try, so the
        # rows that still get here are ones whose book vanished after the
        # resolver settled them; one that did fail to match (match_failures)
        # still says so, never that Goodreads could not be reached. An edition
        # still waiting on Goodreads is left alone. (Parked ones are not here:
        # their rows stop the call before this, see #unsaved_rows?.)
        def settle_unchecked_rows
          unsettled = @import.rows.pending.joins(:goodreads_edition).where(books_goodreads_editions: {book_id: nil})
          unsettled.includes(:goodreads_edition).find_each do |row|
            next if row.goodreads_edition.verification_pending?

            detail = row.match_failures.positive? ? ResolveImport::MATCH_DETAIL : NoUsableAnswer::DETAIL
            row.update!(outcome: :unchecked, outcome_detail: detail, error: row.error.presence || UNMATCHED_ERROR)
          end
        end

        def put_in_shelf_order
          rows = saved_rows
          @review_book_ids = ::Books::Book.where(id: rows.select { |row| review_touched?(row) }.filter_map(&:settled_book_id).uniq)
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

        # A row that recorded a review, or says one was not imported: a review
        # the import wrote, or replaced and then had to delete, moved the
        # book's averages either way.
        def review_touched?(row)
          (row.applied || {})["review_id"].present? || row.error.to_s.start_with?(WriteReviews::ERROR_PREFIX)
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

          # Locked, so a renumbering after a removal cannot land between this
          # read and the write below (see #lock_positions).
          positions = lock_positions(items.map(&:second).uniq).group_by(&:first)
          @rows_by_book = rows.select(&:settled_book_id).group_by(&:settled_book_id)
          @asks = {}
          @shelf_lists = @import.shelf_lists || {}
          moved = []
          items.group_by(&:second).each do |list_id, list_items|
            all = positions.fetch(list_id).map { |_list, id, position| [id, position] }
            next if rearranged?(list_id, all, list_items.map(&:first).min)

            moved.concat(order_list(list_id, list_items, all))
          end
          return if moved.empty?

          write_positions(moved)
          lists = moved.map(&:first).uniq
          ::UserList.where(id: lists).touch_all
          @reordered = lists.size
        end

        # [list id, item id, position] of every item on the lists, each row
        # locked, in position and then id order. Never waited for while
        # holding another row: UserListItem.renumber (what a removal runs
        # after its commit, with no lock of the member's) updates a list's
        # rows in the order the table is read, which is not position order
        # once a list has been moved about, so two that wait on each other's
        # rows deadlock (seen with a removal and this, rows held in opposite
        # orders). The locks are asked for NOWAIT inside a savepoint, which
        # gives up whatever was got, and asked for again a moment later; the
        # renumbering is one short statement. After LOCK_TRIES the call
        # raises, a lock timeout like the one a run already retries.
        def lock_positions(list_ids)
          LOCK_TRIES.times do |attempt|
            rows = nil
            begin
              ActiveRecord::Base.transaction(requires_new: true) do
                rows = ::UserListItem.where(user_list_id: list_ids).order(:position, :id).lock("FOR UPDATE NOWAIT")
                  .pluck(:user_list_id, :id, :position)
              end
              return rows
            rescue ActiveRecord::LockWaitTimeout
              raise if attempt == LOCK_TRIES - 1

              sleep LOCK_RETRY_SECONDS
            end
          end
        end

        # Whether the member rearranged the list since this import first wrote
        # to it: by the flag when it was false then, else by the ids.
        def rearranged?(list_id, items, first)
          recorded = @import.list_orders[list_id.to_s]
          return @lists.find { |list| list.id == list_id }.manually_ordered if recorded == false

          !untouched?(items, first)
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
