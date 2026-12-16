# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # Saves an import's settled books to the member's library (Goodreads
      # import spec §7), as many times as the import has books to give. Not
      # Services::UserLists::AddItem per row: that dates a read item today and
      # fires per-item side effects. The list rules are the same.
      #
      # Called again and again while the import resolves, each call takes the
      # books that have a row not yet saved (lowest row number first, `limit`
      # of them) and writes only what their new rows add, so the library ends
      # as one call with every book settled would have left it. For each book
      # it reads all the import's rows on it, found through the edition's
      # current book, so two books merged between calls come together: saved
      # ones (applied or skipped) and fresh ones (pending).
      #
      # - read, to-read, currently-reading go to the read, want to read and
      #   reading lists. A read book leaves the reading list the first time a
      #   read row arrives, and is never put on it by the same import; a member
      #   who puts it back later is left alone. Read is dated from Date Read,
      #   never today.
      # - Every other shelf, exclusive or not, is a custom list named after the
      #   shelf with hyphens as spaces, matched case-insensitively (`sci-fi`
      #   and `sci fi` are one shelf). A "favorites" shelf is a custom list
      #   too, never the favorites list, which feeds the generated users'
      #   favorites list. The list a shelf was given is kept on the import
      #   (shelf_lists), so a list the member renamed is still found and one
      #   the member deleted is not made again.
      # - New items follow Bookshelves with positions and go after the items
      #   already there; created_at is Date Added, else the import time.
      # - What the import wrote and the member then changed is theirs: an item
      #   they removed is not put back, a date they changed is not moved (a
      #   blank date the import filled, or an item it wrote, follows later
      #   rows; the date the import wrote is recorded per item in `dates`, and
      #   the item is the import's to date only while it still holds that
      #   date), a review they edited or deleted is left. Nothing is deleted
      #   except the reading item a read book replaces. The same file twice
      #   changes nothing.
      # - The review is WriteReviews.
      #
      # Each row's `applied` records the ids it wrote, for Revert (and
      # `dates`, item id => the date the import wrote on it, for items it
      # inserted on a list with completion dates and the member's own items it
      # dated: never "wrote something", and Revert ignores it). A book this import
      # wrote nothing for is skipped, on every row of it.
      #
      # Takes its locks in one order: the import (FOR NO KEY UPDATE, as Revert
      # does), then the books it is about to write on (FOR KEY SHARE, in id
      # order), then the user, then everything else (see #call for why). The
      # books come before the user because the book merger locks its two books
      # first and reaches users, items and reviews only after, and so does
      # PromoteRecords; a save that took the user first and a book later could
      # wait on a merge that waits on it. It never touches the import's
      # updated_at: the recovery sweep reads that as the run's sign of life,
      # and a save is not one.
      class WriteLibrary
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)
        DEFAULT_SHELVES = LibraryRules::DEFAULT_SHELVES
        SKIPPED_DETAIL = "already on your lists"
        REVIEW_BREAK = LibraryRules::REVIEW_BREAK

        # One book's rows: those saved before and those still to save.
        BookRows = Struct.new(:id, :saved, :fresh, keyword_init: true) do
          def rows
            (saved + fresh).sort_by(&:row_number)
          end
        end

        Ask = ShelfAsks::Ask

        # One list item to insert: the list, the book, the ask behind it.
        Want = Struct.new(:list, :book_id, :ask, keyword_init: true)

        # The books chosen kept being merged away or deleted while their locks
        # were taken, attempt after attempt. Nothing is written; the caller's
        # next try chooses again.
        class BooksMoved < StandardError; end

        # How many times the books are chosen again when one of them is gone
        # once the locks are held. A merge takes a moment; five in a row
        # means something else is wrong, and the run or the sweep tries again.
        CHOICE_ATTEMPTS = 5

        def self.call(import:, limit: nil)
          new(import: import, limit: limit).call
        end

        def initialize(import:, limit: nil)
          @import = import
          @user = import.user
          @limit = limit
          @applied = {}
          @completion_changed = false
          @touched_list_ids = Set.new
          @touched_book_ids = Set.new
          @purge_urls = []
        end

        def call
          taken = 0
          # Uncached: a job runs inside the query cache, which another session's
          # commit does not clear, and every read here (parked rows, items,
          # reviews, lists) must see what the member and the resolver have done.
          ActiveRecord::Base.uncached {
            ActiveRecord::Base.transaction do
              # Checked under the lock, on the reloaded row. FOR NO KEY UPDATE, as
              # Revert takes it: SetAside can hold an edition of this import and be
              # handing another to it, and that foreign-key check (KEY SHARE) must
              # not wait for this. It still excludes a rejection, an approval, a
              # run's claim and a Rerun. An import rejected (or rerun by an admin)
              # while this waited is not this save's to write.
              @import.lock!("FOR NO KEY UPDATE")
              next unless @import.in_progress? && !@import.review_rejected?

              settle_unwritable_rows
              books = choose_and_lock_books
              taken = books.size
              if books.any?
                # The member's row lock, the one the list-item controller
                # takes, so a member editing lists meanwhile waits rather than
                # interleaves, and Revert's reading of `applied` is of a
                # finished save. After the import and the books, never before
                # a book (see the class comment). Everything about the member
                # (lists, items, reviews) is read after it; the books and
                # their rows were chosen before it, which is safe because only
                # a save under the import's lock changes a row's outcome or
                # `applied`. Not taken when there is nothing to write.
                @user.lock!
                save(books)
              end
              record_state
            end
          }
          if @purge_urls.any?
            ActiveRecord.after_all_transactions_commit { ::Books::ReadingGoals::PurgeCachedPagesJob.perform_async("books", @purge_urls) }
          end
          @touched_book_ids.each { |book_id| ::Services::Reviews::SummaryRecalculator.recalculate("Books::Book", book_id) }
          Result.new(success?: true, data: @import.rows.group(:outcome).count.symbolize_keys.merge(purge_urls: @purge_urls, books: taken), errors: [])
        end

        private

        # The books to write and their rows, with each book locked FOR KEY
        # SHARE in id order: the merger's FOR UPDATE then waits for this save
        # and a save waits for a merge that has begun, so a book is never
        # deleted between this choice and the insert that names it. KEY SHARE,
        # the weakest lock that still makes a delete wait, so PromoteRecords
        # and the editors, which only update a book, go on. A chosen book that is gone once the
        # locks are held was merged away or deleted meanwhile: its editions
        # now name another book, so the choice is made again from the start.
        # The locks of a failed attempt are given up first (a savepoint), or
        # the next attempt would take lower ids after higher ones, the order
        # the merger deadlocks on. After CHOICE_ATTEMPTS the call raises,
        # never reporting no books while a settled row is still pending.
        def choose_and_lock_books
          CHOICE_ATTEMPTS.times do
            books = nil
            ActiveRecord::Base.transaction(requires_new: true) do
              books = ready_books
              ids = books.map(&:id).sort
              kept = ids.empty? ? [] : ::Books::Book.where(id: ids).order(:id).lock("FOR KEY SHARE").pluck(:id)
              if kept.size != ids.size
                books = nil
                raise ActiveRecord::Rollback
              end
            end
            return books if books
          end
          raise BooksMoved, "the books of import #{@import.id} were merged or deleted while their locks were taken, #{CHOICE_ATTEMPTS} times"
        end

        # Pending rows that cannot be written: a parked edition's rows are
        # parked, whenever this runs. An edition still waiting on Goodreads is
        # left alone: the import is not finished with it. Rows on an edition
        # the resolver never settled are FinishLibrary's, once the import is
        # writing; until then the edition may still be settled. The database
        # picks the parked ones, because a big import has thousands of rows on
        # editions still resolving and loading them each call is what this
        # avoids.
        def settle_unwritable_rows
          parked = ::Books::GoodreadsEdition.resolutions.fetch(:parked)
          @import.rows.pending.joins(:goodreads_edition)
            .where(books_goodreads_editions: {book_id: nil, resolution: parked})
            .includes(:goodreads_edition).find_each do |row|
            edition = row.goodreads_edition
            next if edition.verification_pending?

            row.update!(outcome: :parked, outcome_detail: SettleEdition::PARKED_DETAIL.fetch(edition.verification.to_sym, "not found on Goodreads"))
          end
        end

        # The books with a pending row on a settled edition, lowest row number
        # first, with every row of the import still in play on each (rows given
        # up on, parked or failed take no part).
        def ready_books
          # One statement, so the books chosen and their rows come from one
          # snapshot: a merge that commits meanwhile moves editions either
          # before it or after it, never between a choice and a read. The
          # book of each row is the one this statement saw on its edition
          # (settled_book_id), never read again. The whole call runs uncached
          # (see #call), so a call repeated inside one job never reads an old
          # answer.
          ready = @import.rows.pending.joins(:goodreads_edition).where.not(books_goodreads_editions: {book_id: nil})
            .group("books_goodreads_editions.book_id").order(Arel.sql("MIN(books_goodreads_import_rows.row_number)"))
            .select("books_goodreads_editions.book_id")
          ready = ready.limit(@limit) if @limit
          rows = @import.rows.where(outcome: [:pending, :applied, :skipped]).joins(:goodreads_edition)
            .where("books_goodreads_editions.book_id IN (#{ready.to_sql})")
            .select("books_goodreads_import_rows.*, books_goodreads_editions.book_id AS settled_book_id")
            .order(:row_number).to_a
          rows.group_by(&:settled_book_id).map do |book_id, book_rows|
            saved, pending = book_rows.partition { |row| row.applied? || row.skipped? }
            BookRows.new(id: book_id, saved: saved, fresh: pending)
          end.sort_by { |book| book.fresh.first.row_number }
        end

        def save(books)
          @shelf_lists = @import.shelf_lists.deep_dup
          @list_orders = @import.list_orders.deep_dup
          books.each { |book| book.rows.each { |row| @applied[row.id] = (row.applied || {}).deep_dup } }
          write_items(books)
          @touched_book_ids.merge(WriteReviews.call(user: @user, import: @import, books: books, applied: @applied))
          finish(books)
          ::UserList.where(id: @touched_list_ids.to_a).touch_all if @touched_list_ids.any?
          @purge_urls = ::Services::Books::ReadingGoals::DestructionInvalidator.for_user(user: @user) if @completion_changed
        end

        # skipped_count and shelf_lists, without touching updated_at.
        def record_state
          attributes = {skipped_count: @import.rows.skipped.count}
          attributes[:shelf_lists] = @shelf_lists if @shelf_lists
          attributes[:list_orders] = @list_orders if @list_orders
          @import.update_columns(attributes)
        end

        def write_items(books)
          @defaults = LibraryRules.default_lists(@user)
          user_lists = ::Books::UserList.where(user: @user).to_a
          @lists_by_id = user_lists.index_by(&:id)
          @custom_by_name = user_lists.select(&:custom?).index_by { |list| list.name.downcase.squish }
          remove_from_reading(books)
          items = existing_items(books)
          inserts = Hash.new { |hash, list| hash[list] = {} }

          books.each do |book|
            saved_asks = ShelfAsks.asks(book.saved)
            ours = held_ids(book, "list_item_ids")
            ShelfAsks.asks(book.rows).each do |key, ask|
              if saved_asks.key?(key)
                update_saved(book, ask, saved_asks[key], items, ours)
              else
                add(book, ask, items, inserts)
              end
            end
          end
          inserts.each { |user_list, wants| insert(user_list, wants.values) }
        end

        # The first read row for a book takes it off the reading list; a saved
        # one already did, and the member may have started it again since.
        def reading_replaced?(book)
          read = ->(row) { row.exclusive_shelf == "read" }
          book.fresh.any?(&read) && book.saved.none?(&read)
        end

        # An import that has put a book on reading and on read (two books
        # merged, say) takes the reading item it wrote off, whenever the read
        # row came. The member's own reading item goes only with the first read
        # row. Ids leave the rows that wrote them, so Revert is not sent after
        # what is gone.
        def remove_from_reading(books)
          reading = @defaults[:reading]
          return if reading.nil?

          readers = books.select { |book| book.rows.any? { |row| row.exclusive_shelf == "read" } }
          return if readers.empty?

          first = readers.select { |book| reading_replaced?(book) }.map(&:id).to_set
          removed = reading.user_list_items.where(listable_type: "Books::Book", listable_id: readers.map(&:id)).select do |item|
            first.include?(item.listable_id) || held_ids(readers.find { |book| book.id == item.listable_id }, "list_item_ids").include?(item.id)
          end
          removed.each(&:destroy!)
          gone = removed.map(&:id)
          readers.each do |book|
            book.rows.each do |row|
              @applied[row.id]["list_item_ids"]&.reject! { |id| gone.include?(id) }
              @applied[row.id]["dates"]&.reject! { |id, _date| gone.include?(id.to_i) }
            end
          end
        end

        def existing_items(books)
          ::UserListItem.where(user_list_id: @lists_by_id.keys, listable_type: "Books::Book", listable_id: books.map(&:id))
            .index_by { |item| [item.user_list_id, item.listable_id] }
        end

        def held_ids(book, key)
          book.saved.flat_map { |row| @applied[row.id][key] || [] }.to_set
        end

        # A shelf a saved row already asked for: its list was dealt with then.
        # The list is looked up, never made. An item the member removed stays
        # removed. An item whose date the import wrote (`dates`) is still the
        # import's to date while it holds that date; any other date is the
        # member's, for good. Rows saved before `dates` existed fall back to
        # asking whether the item is one the import inserted and still holds
        # the date the saved rows give. An item that is the member's own and
        # blank is dated only if the saved rows gave no date (a member who
        # cleared a date, or put the book back undated, is not filled again).
        # An item the import inserted also takes an earlier Date Added.
        def update_saved(book, ask, saved_ask, items, ours)
          list = known_list(ask.key)
          item = list && items[[list.id, book.id]]
          return unless item

          mine = ours.include?(item.id)
          recorded = recorded_dates(book)
          date = LibraryRules.completed_on(list, ask.rows)
          saved_date = LibraryRules.completed_on(list, saved_ask.rows)
          follows = if recorded.key?(item.id.to_s)
            recorded[item.id.to_s] == item.completed_on&.iso8601
          elsif mine
            item.completed_on == saved_date
          end
          changes = {}
          if (follows || (!mine && !recorded.key?(item.id.to_s) && item.completed_on.blank? && saved_date.nil?)) &&
              date && date != item.completed_on
            changes[:completed_on] = date
            store_date(book, ask, item, date)
          end
          created = created_at(ask)
          changes[:created_at] = created if mine && item.created_at != created
          return if changes.empty?

          item.update!(changes)
          @completion_changed ||= changes.key?(:completed_on)
          @touched_list_ids << item.user_list_id
        end

        # A shelf no saved row has asked for: its list is found, or made when
        # this import has not given the shelf a list yet. Then the book is
        # added, or its blank date filled if it is on the list already.
        def add(book, ask, items, inserts)
          list = list_for(ask)
          return unless list

          item = items[[list.id, book.id]]
          unless item
            queued = inserts[list][book.id]
            if queued
              # Two shelves that lead to one list: one item, from both asks.
              queued.ask = ShelfAsks.combine(queued.ask, ask)
            else
              inserts[list][book.id] = Want.new(list: list, book_id: book.id, ask: ask)
            end
            return
          end

          date = LibraryRules.completed_on(list, ask.rows)
          return if date.nil? || item.completed_on.present?

          item.update!(completed_on: date)
          store_date(book, ask, item, date)
          @completion_changed = true
          @touched_list_ids << item.user_list_id
        end

        def recorded_dates(book)
          book.saved.reduce({}) { |all, row| all.merge(@applied[row.id]["dates"] || {}) }
        end

        # The date the import wrote on an item, kept on the row that already
        # records the item's date, else on the first pending row of the ask.
        def store_date(book, ask, item, date)
          holder = book.rows.find { |row| @applied[row.id]["dates"]&.key?(item.id.to_s) }
          holder ||= ask.rows.find(&:pending?) || ask.rows.first
          (@applied[holder.id]["dates"] ||= {})[item.id.to_s] = date.iso8601
        end

        # The list a shelf was given, without making one: by id when the
        # import recorded it (nil if the member deleted it), else by name.
        def known_list(key)
          return @defaults.fetch(DEFAULT_SHELVES[key.to_s]) if key.is_a?(Symbol)

          entry = @shelf_lists[key]
          entry ? @lists_by_id[entry["id"]] : @custom_by_name[key]
        end

        # known_list, and a custom list is made when there is none and this
        # import has not given the shelf one: an id on record whose list is
        # gone is the member's deletion, and nothing is written for the shelf.
        def list_for(ask)
          return known_list(ask.key) if ask.key.is_a?(Symbol) || @shelf_lists.key?(ask.key)

          list = @custom_by_name[ask.key]
          created = list.nil?
          list ||= ::Books::UserList.create!(user: @user, list_type: :custom, name: ask.names.first.tr("-", " ").squish)
          @lists_by_id[list.id] = @custom_by_name[ask.key] = list
          @shelf_lists[ask.key] = {"id" => list.id, "created" => created}
          list
        end

        def created_at(ask)
          ask.rows.filter_map(&:date_added).min&.in_time_zone || @import.created_at
        end

        def insert(user_list, wants)
          # Whether the member had put this list in their own order before this
          # import first wrote to it: what FinishLibrary reads to tell a member
          # rearranging the list from the import's own work. Read here, under
          # the user's lock, from the list loaded under it.
          @list_orders[user_list.id.to_s] = user_list.manually_ordered unless @list_orders.key?(user_list.id.to_s)
          start = ::UserListItem.where(user_list_id: user_list.id).maximum(:position).to_i
          ordered = wants.sort_by { |want| ShelfAsks.insert_key(want.ask) }
          now = Time.current
          records = ordered.each_with_index.map do |want, index|
            {user_list_id: user_list.id, listable_type: "Books::Book", listable_id: want.book_id,
             position: start + index + 1, completed_on: LibraryRules.completed_on(user_list, want.ask.rows),
             created_at: created_at(want.ask), updated_at: now}
          end
          inserted = ::UserListItem.insert_all(records, unique_by: :index_user_list_items_on_list_and_listable_unique,
            returning: %w[id listable_id])
          by_book = ordered.index_by(&:book_id)
          inserted.rows.each do |id, listable_id|
            want = by_book.fetch(listable_id)
            recorder = @applied[want.ask.rows.first.id]
            (recorder["list_item_ids"] ||= []) << id
            date = LibraryRules.completed_on(user_list, want.ask.rows)
            (recorder["dates"] ||= {})[id.to_s] = date&.iso8601 if user_list.completed_on_enabled?
            @completion_changed ||= date.present?
          end
          @touched_list_ids << user_list.id if inserted.rows.any?
        end

        # Every row of a book that was saved or is now saved gets the book's
        # outcome: applied if any row of it holds an item or a review, else
        # skipped. Changing the dates of items that were already there is not
        # writing.
        def finish(books)
          books.each do |book|
            wrote = book.rows.any? { |row| @applied[row.id].values_at("list_item_ids", "review_id").any?(&:present?) }
            book.rows.each do |row|
              applied = @applied[row.id].reject { |_key, value| value.blank? }
              row.assign_attributes(outcome: wrote ? :applied : :skipped, outcome_detail: wrote ? nil : SKIPPED_DETAIL, applied: applied)
              row.save! if row.changed?
            end
          end
        end
      end
    end
  end
end
