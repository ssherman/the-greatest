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
      # Runs under the import's lock and then the user's row lock, in the
      # order Revert takes them and for its reasons (see #call). It never
      # touches the import's updated_at: the recovery sweep reads that as the
      # run's sign of life, and a save is not one.
      class WriteLibrary
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)
        DEFAULT_SHELVES = LibraryRules::DEFAULT_SHELVES
        SKIPPED_DETAIL = "already on your lists"
        UNMATCHED_ERROR = "could not be matched to a book"
        REVIEW_BREAK = LibraryRules::REVIEW_BREAK

        # One book's rows: those saved before and those still to save.
        BookRows = Struct.new(:id, :saved, :fresh, keyword_init: true) do
          def rows
            (saved + fresh).sort_by(&:row_number)
          end
        end

        # What some rows ask of one list: its shelf key, the shelf names the
        # rows spell it with (Bookshelves keys positions by those), the rows.
        Ask = Struct.new(:key, :names, :rows, keyword_init: true)

        # One list item to insert: the list, the book, the ask behind it.
        Want = Struct.new(:list, :book_id, :ask, keyword_init: true)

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

              # The member's row lock, the one the list-item controller takes, so
              # a member editing lists meanwhile waits rather than interleaves,
              # and Revert's reading of `applied` is of a finished save. After the
              # import, before anything else: the order Revert takes them in.
              @user.lock!
              settle_unwritable_rows
              books = ready_books
              taken = books.size
              save(books) if books.any?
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

        # Pending rows that cannot be written: a parked edition's rows are
        # parked, whenever this runs. An edition the resolver never settled
        # leaves its rows unchecked (nothing confirmed the book), with the
        # resolver's error, but only once the import is writing: until then it
        # may still be settled. An edition still waiting on Goodreads is left
        # alone: the import is not finished with it. A row whose matching
        # failed is set aside by ResolveImport on its last try, so the rows
        # that still reach the last branch are ones whose book vanished after
        # the resolver settled them; one that did fail to match
        # (match_failures) still says so, never that Goodreads could not be
        # reached.
        def settle_unwritable_rows
          unsettled = @import.rows.pending.joins(:goodreads_edition).where(books_goodreads_editions: {book_id: nil})
          # Until the import is writing only a parked edition's rows are touched,
          # and the database picks them: a big import has thousands of rows on
          # editions still resolving, and loading them each call is what this
          # avoids.
          unsettled = unsettled.where(books_goodreads_editions: {resolution: ::Books::GoodreadsEdition.resolutions.fetch(:parked)}) unless @import.writing?
          unsettled.includes(:goodreads_edition).find_each do |row|
            edition = row.goodreads_edition
            next if edition.verification_pending?

            if edition.parked?
              row.update!(outcome: :parked, outcome_detail: SettleEdition::PARKED_DETAIL.fetch(edition.verification.to_sym, "not found on Goodreads"))
            elsif @import.writing?
              detail = row.match_failures.positive? ? ResolveImport::MATCH_DETAIL : NoUsableAnswer::DETAIL
              row.update!(outcome: :unchecked, outcome_detail: detail, error: row.error.presence || UNMATCHED_ERROR)
            end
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
          # (settled_book_id), never read again. Uncached, so a call repeated
          # inside one job (Sidekiq runs inside the query cache, which another
          # session's commit does not clear) never reads an old answer.
          ready = @import.rows.pending.joins(:goodreads_edition).where.not(books_goodreads_editions: {book_id: nil})
            .group("books_goodreads_editions.book_id").order(Arel.sql("MIN(books_goodreads_import_rows.row_number)"))
            .select("books_goodreads_editions.book_id")
          ready = ready.limit(@limit) if @limit
          rows = ::Books::GoodreadsImportRow.uncached do
            @import.rows.where(outcome: [:pending, :applied, :skipped]).joins(:goodreads_edition)
              .where("books_goodreads_editions.book_id IN (#{ready.to_sql})")
              .select("books_goodreads_import_rows.*, books_goodreads_editions.book_id AS settled_book_id")
              .order(:row_number).to_a
          end
          rows.group_by(&:settled_book_id).map do |book_id, book_rows|
            saved, pending = book_rows.partition { |row| row.applied? || row.skipped? }
            BookRows.new(id: book_id, saved: saved, fresh: pending)
          end.sort_by { |book| book.fresh.first.row_number }
        end

        def save(books)
          @shelf_lists = @import.shelf_lists.deep_dup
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
            saved_asks = asks(book.saved)
            ours = held_ids(book, "list_item_ids")
            asks(book.rows).each do |key, ask|
              if saved_asks.key?(key)
                update_saved(book, ask, saved_asks[key], items, ours)
              else
                add(book, ask, items, inserts)
              end
            end
          end
          inserts.each { |user_list, wants| insert(user_list, wants.values) }
        end

        # What the rows ask of each list, by shelf key: the three default
        # shelves as they are, any other shelf by name with hyphens as spaces.
        def asks(rows)
          asks = {}
          rows.each do |row|
            names = []
            names << row.exclusive_shelf if row.exclusive_shelf.present?
            row.shelves.each { |shelf| names << shelf unless DEFAULT_SHELVES.key?(shelf) }
            names.uniq.each do |name|
              ask = (asks[shelf_key(name)] ||= Ask.new(key: shelf_key(name), names: [], rows: []))
              ask.names << name unless ask.names.include?(name)
              ask.rows << row unless ask.rows.include?(row)
            end
          end
          asks.delete(:"currently-reading") if asks.key?(:read)
          asks.each_value { |ask| ask.rows.sort_by!(&:row_number) }
        end

        # A default shelf's key is a symbol of its raw name; any other shelf's
        # is a string, so a custom shelf that normalises to "read" (`read-`)
        # stays a custom list.
        def shelf_key(name)
          DEFAULT_SHELVES.key?(name) ? name.to_sym : name.tr("-", " ").squish.downcase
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
              queued.ask = Ask.new(key: queued.ask.key, names: (queued.ask.names + ask.names).uniq,
                rows: (queued.ask.rows + ask.rows).uniq.sort_by(&:row_number))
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
          start = ::UserListItem.where(user_list_id: user_list.id).maximum(:position).to_i
          ordered = wants.sort_by do |want|
            positions = want.ask.rows.flat_map { |row| want.ask.names.filter_map { |name| row.shelf_positions[name] } }
            [positions.min || Float::INFINITY, want.ask.rows.first.row_number]
          end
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
