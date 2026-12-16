# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module GoodreadsImports
      # An import's batch saves against everything else that touches the same
      # books and lists at the same moment, on real connections (as
      # settle_edition_concurrency_test.rb): transactional tests are off, so
      # teardown deletes every row the test wrote. Each interleaving is forced,
      # never left to luck: a SQL subscriber pauses the thread that should wait
      # at the exact statement, a merge is held open in its own precondition,
      # and a test that says a thread waits proves it from pg_stat_activity.
      # Every thread is joined with a timeout so a hang fails the test.
      class SaveConcurrencyTest < ActiveSupport::TestCase
        include GoodreadsImportHelper

        self.use_transactional_tests = false

        TITLE = "Save Concurrency"
        EMAIL = "save-concurrency-%d@example.com"
        JOIN_SECONDS = 20

        # Loaded before any thread starts: autoloading in a thread while this
        # one holds the load interlock would deadlock.
        PRELOADED = [WriteLibrary, SaveSettled, FinishLibrary, Revert, SetAside, DeleteCreated, WriteReviews, LibraryRules,
          ShelfAsks, ::Books::Book::Merger, ::Services::UserLists::RemoveItem, ::Services::UserLists::MoveItem,
          ::Services::UserLists::OwnerMutation, ::Services::UserLists::EnsureDefaults, ::Services::Reviews::SummaryRecalculator,
          ::Services::Books::ReadingGoals::DestructionInvalidator, ::Services::DuplicateCandidates::RecordMerge,
          ::Services::BooksMigration::RedirectRecorder, ::Services::Books::BuyLinks::Sync, ::RecordRedirect, ::ReviewSummary,
          ::Books::GoodreadsImportRecord, ::Books::GoodreadsEdition, ::Books::UserList, ::UserListItem, ::Review,
          ::SearchIndexRequest, ::MatchDecision].freeze

        # A thread on its own connection, with that connection's backend pid
        # (what pg_stat_activity knows it by).
        Apart = Struct.new(:thread, :pid)

        setup do
          ::Books::ReadingGoals::PurgeCachedPagesJob.stubs(:perform_async)
          ::Books::PurgeShowPagesJob.stubs(:perform_async)
          ::GenerateUserFavoritesListsJob.stubs(:perform_async)
          @apart = []
          @users = []
          @books = []
          @imports = []
          @user = make_user
          @import = make_import(@user)
          @source = make_book("Source")
          @target = make_book("Target")
          ActiveRecord::Base.connection.execute("SET lock_timeout = '10s'")
        end

        # Every step runs even if an earlier one fails, and whatever a failed
        # test left paused finishes first, so nothing commits after the cleanup.
        teardown do
          @apart.each { |apart| apart.thread.join(JOIN_SECONDS) if apart.thread.alive? }
        ensure
          begin
            ActiveRecord::Base.connection.execute("RESET lock_timeout")
          ensure
            cleanup
          end
        end

        # A merge of the source into the target that commits from another
        # connection between the batch's choice of books and its insert.
        test "a merge that commits between the choice and the insert leaves one item and one review on the target" do
          row(@source, rating: 4, review_body: "Worth it.")

          merged = nil
          result = after_choice(-> { merged = result_of(merge_apart) }) { WriteLibrary.call(import: @import) }

          assert merged.success?, merged.errors.inspect
          assert_equal 1, result.data[:books]
          assert_merged_library
        end

        test "a book merged away again and again is chosen anew a few times, then the save raises with nothing written, and the next save writes" do
          chain = [@source, @target] + %w[Third Fourth Fifth Sixth].map { |name| make_book(name) }
          row(chain.first)
          merges = 0
          hook = lambda do
            merges += 1
            assert result_of(merge_apart(source: chain[merges - 1], target: chain[merges])).success?
          end

          assert_raises(WriteLibrary::BooksMoved) { after_choice(hook, every: true) { WriteLibrary.call(import: @import) } }

          assert_equal WriteLibrary::CHOICE_ATTEMPTS, merges
          assert_empty read_items(@user)
          assert_equal "pending", @import.rows.sole.outcome

          assert_equal 1, WriteLibrary.call(import: @import).data[:books]
          assert_equal [chain[WriteLibrary::CHOICE_ATTEMPTS].id], read_items(@user).map(&:first)
        end

        # What the merger and PromoteRecords do: hold a book, then reach the
        # member. A save that held the member first and then waited for the
        # book would be one side of a cycle with that.
        test "something that holds a book and then needs the member does not deadlock with a save that needs the book" do
          row(@source, rating: 4, review_body: "Worth it.")
          locked = Thread::Queue.new
          release = Thread::Queue.new
          holding = apart do
            ActiveRecord::Base.transaction do
              ::Books::Book.lock.find(@source.id)
              locked << true
              waiting { release.pop(timeout: 15) }
              ::User.lock.find(@user.id)
            end
          end
          assert waiting { locked.pop(timeout: 10) }, "the book was never locked"

          saving = apart { WriteLibrary.call(import: ::Books::GoodreadsImport.find(@import.id)) }
          assert waits_on_lock?(saving), "the save never waited for the book"
          release << true

          result_of(holding)
          assert_equal 1, result_of(saving).data[:books]
          assert_equal [@source.id], read_items(@user).map(&:first)
        end

        test "a merge that gets the books first makes the save wait, and the save then writes on the target" do
          row(@source, rating: 4, review_body: "Worth it.")
          merge = merge_apart(hold: true)
          saving = apart { WriteLibrary.call(import: ::Books::GoodreadsImport.find(@import.id)) }

          assert waits_on_lock?(saving), "the save never waited for the merge"
          merge.release << true

          assert result_of(merge).success?
          assert_equal 1, result_of(saving).data[:books]
          assert_merged_library
        end

        test "a save that holds the books makes the merge wait, and the merge then carries the library to the target" do
          row(@source, rating: 4, review_body: "Worth it.")
          held = Thread::Queue.new
          release = Thread::Queue.new
          saving = apart do
            pause_after(/FOR KEY SHARE/, held, release) { WriteLibrary.call(import: ::Books::GoodreadsImport.find(@import.id)) }
          end
          assert waiting { held.pop(timeout: 10) }, "the save never took the books"

          merge = merge_apart
          assert waits_on_lock?(merge), "the merge never waited for the save"
          release << true

          assert_equal 1, result_of(saving).data[:books]
          assert result_of(merge).success?
          assert_merged_library
        end

        test "the run and a settle job save one import at once: each book once, the second waits for the first" do
          books = [@source, @target, make_book("Third")]
          books.each { |book| row(book) }
          ::Rails.application.config.x.goodreads_imports.stubs(:save_books).returns(1)
          held = Thread::Queue.new
          release = Thread::Queue.new
          run = apart do
            pause_after(/FOR KEY SHARE/, held, release) { SaveSettled.call(import: ::Books::GoodreadsImport.find(@import.id), heartbeat: true) }
          end
          assert waiting { held.pop(timeout: 10) }, "the run never took its first batch"

          settle = apart { SaveSettled.for_goodreads_id(@import.rows.first.goodreads_edition.goodreads_book_id) }
          assert waits_on_lock?(settle), "the settle job never waited for the run"
          release << true
          result_of(run)
          result_of(settle)

          assert_equal books.map(&:id).sort, read_items(@user).map(&:first).sort
          assert_equal [1, 2, 3], read_items(@user).map(&:last).sort
          assert_equal ["applied"], @import.rows.reload.map(&:outcome).uniq
          item_ids = @import.rows.flat_map { |saved| saved.applied["list_item_ids"] }
          assert_equal item_ids.uniq.sort, ::UserListItem.where(user_list: read_list(@user)).pluck(:id).sort
          assert_equal 3, item_ids.size
        end

        test "a rejection that comes while a batch holds its locks waits for it, then removes that batch too" do
          own = read_list(@user).user_list_items.create!(listable: make_book("Own"))
          [@source, @target].each { |book| row(book, rating: 5, review_body: "Good.") }
          held = Thread::Queue.new
          release = Thread::Queue.new
          saving = apart do
            pause_after(/FOR KEY SHARE/, held, release) { WriteLibrary.call(import: ::Books::GoodreadsImport.find(@import.id)) }
          end
          assert waiting { held.pop(timeout: 10) }, "the save never took its books"

          rejecting = apart { Revert.call(import: ::Books::GoodreadsImport.find(@import.id), reviewer: users(:admin_user)) }
          assert waits_on_lock?(rejecting), "the rejection never waited for the save"
          release << true

          assert_equal 2, result_of(saving).data[:books]
          assert result_of(rejecting).success?
          assert_equal [[own.listable_id, 1]], read_items(@user)
          assert_not ::Review.exists?(user: @user)
          assert_equal ["rejected", "failed"], [@import.reload.review_status, @import.status]
          assert_empty @import.rows.where("applied != '{}'::jsonb")
        end

        test "a batch that comes after a rejection writes nothing" do
          [@source, @target].each { |book| row(book, rating: 5, review_body: "Good.") }
          held = Thread::Queue.new
          release = Thread::Queue.new
          rejecting = apart do
            pause_after(/"users".*FOR UPDATE/, held, release) { Revert.call(import: ::Books::GoodreadsImport.find(@import.id), reviewer: users(:admin_user)) }
          end
          assert waiting { held.pop(timeout: 10) }, "the rejection never took the member"

          saving = apart { WriteLibrary.call(import: ::Books::GoodreadsImport.find(@import.id)) }
          assert waits_on_lock?(saving), "the save never waited for the rejection"
          release << true

          assert result_of(rejecting).success?
          assert_equal 0, result_of(saving).data[:books]
          assert_empty read_items(@user)
          assert_not ::Review.exists?(user: @user)
        end

        test "a member moving an item while a batch saves: both go through, positions are 1..N" do
          mine = [make_book("Mine 1"), make_book("Mine 2")].map { |book| read_list(@user).user_list_items.create!(listable: book) }
          [@source, @target].each { |book| row(book) }
          held = Thread::Queue.new
          release = Thread::Queue.new
          saving = apart do
            pause_after(/"users".*FOR UPDATE/, held, release) { WriteLibrary.call(import: ::Books::GoodreadsImport.find(@import.id)) }
          end
          assert waiting { held.pop(timeout: 10) }, "the save never took the member"

          moving = apart { move_to(mine.last, 1) }
          assert waits_on_lock?(moving), "the move never waited for the save"
          release << true

          assert_equal 2, result_of(saving).data[:books]
          assert result_of(moving).success?
          assert_equal [1, 2, 3, 4], read_items(@user).map(&:last).sort
          assert_equal [mine.last.listable_id, mine.first.listable_id], read_items(@user).sort_by(&:last).first(2).map(&:first)
        end

        test "a batch that comes while a member is moving an item waits for the member, then appends" do
          mine = [make_book("Mine 1"), make_book("Mine 2")].map { |book| read_list(@user).user_list_items.create!(listable: book) }
          [@source, @target].each { |book| row(book) }
          held = Thread::Queue.new
          release = Thread::Queue.new
          moving = apart do
            ::Services::UserLists::OwnerMutation.call(owner: ::User.find(@user.id)) do
              ::Services::UserLists::MoveItem.call(item: ::UserListItem.find(mine.last.id), to_position: 1)
              held << true
              waiting { release.pop(timeout: 15) }
            end
          end
          assert waiting { held.pop(timeout: 10) }, "the move never started"

          saving = apart { WriteLibrary.call(import: ::Books::GoodreadsImport.find(@import.id)) }
          assert waits_on_lock?(saving), "the save never waited for the member"
          release << true

          assert_equal 2, result_of(saving).data[:books]
          result_of(moving)
          assert_equal [1, 2, 3, 4], read_items(@user).map(&:last).sort
          assert_equal [mine.last.listable_id, mine.first.listable_id], read_items(@user).sort_by(&:last).first(2).map(&:first)
        end

        test "SetAside handing an edition to an import whose batch is saving does not wait for it" do
          row(@source)
          other = make_import(make_user)
          waiting_edition = goodreads_edition(title: "#{TITLE} Waiting", verification: :pending, pending_import: other)
          other.rows.create!(row_number: 1, goodreads_edition: waiting_edition)
          @import.rows.create!(row_number: 2, goodreads_edition: waiting_edition)
          held = Thread::Queue.new
          release = Thread::Queue.new
          saving = apart do
            pause_after(/FOR KEY SHARE/, held, release) { WriteLibrary.call(import: ::Books::GoodreadsImport.find(@import.id)) }
          end
          assert waiting { held.pop(timeout: 10) }, "the save never took its books"

          handing = apart { SetAside.call(rows: ::Books::GoodreadsImportRow.where(import_id: other.id), detail: "import rejected") }
          assert_equal 1, result_of(handing).data[:rows].size
          assert_equal @import.id, waiting_edition.reload.pending_import_id
          release << true

          assert_equal 1, result_of(saving).data[:books]
          assert_equal "pending", @import.rows.find_by!(row_number: 2).outcome
        end

        test "two members' imports saving the same books at once do not wait for each other" do
          books = [@source, @target, make_book("Third")]
          other = make_import(make_user)
          books.each { |book| row(book) }
          books.reverse_each { |book| row(book, import: other) }
          held = Thread::Queue.new
          release = Thread::Queue.new
          first = apart do
            pause_after(/FOR KEY SHARE/, held, release) { WriteLibrary.call(import: ::Books::GoodreadsImport.find(@import.id)) }
          end
          assert waiting { held.pop(timeout: 10) }, "the first save never took its books"

          second = apart { WriteLibrary.call(import: ::Books::GoodreadsImport.find(other.id)) }
          assert_equal 3, result_of(second).data[:books]
          release << true

          assert_equal 3, result_of(first).data[:books]
          [@user, other.user].each do |member|
            assert_equal books.map(&:id).sort, read_items(member).map(&:first).sort
            assert_equal [1, 2, 3], read_items(member).map(&:last).sort
          end
        end

        # The list the import wrote in four batches, in the order the books
        # settled, which is the reverse of the shelf order: FinishLibrary has
        # to move every item.
        def written_in_four_batches
          @books_in_order = %w[One Two Three Four].map { |name| make_book(name) }
          @books_in_order.each_with_index { |book, index| row(book, shelf_positions: {"read" => 4 - index}) }
          4.times { WriteLibrary.call(import: @import, limit: 1) }
          @import.reload
          @items = read_list(@user).user_list_items.order(:position).to_a
          assert_equal [1, 2, 3, 4], @items.map(&:position)
        end

        test "FinishLibrary putting the list in order while a member removes an item: nobody deadlocks, positions are 1..N" do
          written_in_four_batches
          held = Thread::Queue.new
          release = Thread::Queue.new
          finishing = apart do
            pause_after(/ORDER BY.*position.*FOR UPDATE/m, held, release) { FinishLibrary.call(import: ::Books::GoodreadsImport.find(@import.id)) }
          end
          assert waiting { held.pop(timeout: 10) }, "FinishLibrary never locked the items"

          removing = apart { ::Services::UserLists::RemoveItem.call(item: ::UserListItem.find(@items.first.id)) }
          assert waits_on_lock?(removing), "the removal never waited for FinishLibrary"
          release << true

          assert result_of(finishing).success?
          assert result_of(removing).success?
          assert_equal [1, 2, 3], read_items(@user).map(&:last)
          assert_equal @books_in_order.drop(1).reverse.map(&:id), read_items(@user).map(&:first)
        end

        test "a removal that has committed and not yet renumbered meets FinishLibrary holding the list: nobody deadlocks" do
          written_in_four_batches
          # The heap holds the rows in the reverse of their position order, as
          # it does for a list that has been moved about: a statement that
          # walks the table locks them in that order.
          @items.reverse_each { |item| ::UserListItem.connection.execute("UPDATE user_list_items SET updated_at = now() WHERE id = #{item.id}") }
          middle = hold_apart { ::UserListItem.lock.find(@items[2].id) }
          committed = Thread::Queue.new
          resume = Thread::Queue.new
          removing = apart do
            pause_after(/\ACOMMIT/, committed, resume) { ::Services::UserLists::RemoveItem.call(item: ::UserListItem.find(@items.first.id)) }
          end
          assert waiting { committed.pop(timeout: 10) }, "the removal never committed"

          tries = Thread::Queue.new
          finishing = apart { tell_on(/NOWAIT/, tries) { FinishLibrary.call(import: ::Books::GoodreadsImport.find(@import.id)) } }
          resume << true
          assert waits_on_lock?(removing), "the renumbering never waited"
          2.times { assert waiting { tries.pop(timeout: 10) }, "FinishLibrary did not ask for the items again" }
          middle.release << true

          assert result_of(finishing).success?
          result_of(removing)
          result_of(middle)
          assert_equal [1, 2, 3], read_items(@user).map(&:last)
          assert_equal @books_in_order.drop(1).reverse.map(&:id), read_items(@user).map(&:first)
        end

        private

        def assert_merged_library
          lists = ::Books::UserList.where(user: @user).select(:id)
          items = ::UserListItem.where(user_list_id: lists).to_a
          reviews = ::Review.where(user: @user).to_a
          assert_equal [[@target.id]], [items.map(&:listable_id)]
          assert_equal [@target.id], reviews.map(&:reviewable_id)
          saved = @import.rows.sole.reload
          assert_equal "applied", saved.outcome
          assert_equal items.map(&:id), saved.applied["list_item_ids"]
          assert_equal reviews.first.id, saved.applied["review_id"]
          assert_not ::Books::Book.exists?(@source.id)
        end

        def make_user
          ::User.create!(email: format(EMAIL, SecureRandom.random_number(1_000_000_000)), role: :user, email_verified: false).tap { |user| @users << user }
        end

        def read_list(user)
          ::Books::UserList.find_by!(user: user, list_type: :read)
        end

        def read_items(user)
          ::UserListItem.where(user_list: read_list(user)).order(:position).pluck(:listable_id, :position)
        end

        def move_to(item, position)
          ::Services::UserLists::OwnerMutation.call(owner: ::User.find(item.user_list.user_id)) do
            ::Services::UserLists::MoveItem.call(item: ::UserListItem.find(item.id), to_position: position)
          end
        end

        def make_book(name)
          ::Books::Book.create!(title: "#{TITLE} #{name}", provisional: false).tap { |book| @books << book }
        end

        def make_import(user)
          ::Books::GoodreadsImport.create!(user: user, status: :writing, created_at: Time.zone.local(2026, 9, 1, 12)).tap { |import| @imports << import }
        end

        # A row of the import on an edition already resolved to `book`.
        def row(book, import: @import, number: import.rows.count + 1, **attributes)
          edition = goodreads_edition(title: "#{TITLE} #{book.id} #{number} #{import.id}", book: book, resolution: :matched, resolved_at: Time.current)
          import.rows.create!({row_number: number, goodreads_edition: edition, exclusive_shelf: "read"}.merge(attributes))
        end

        # Merges the source into the target from its own connection. With
        # hold: the merge stops right after it has locked both books (its
        # precondition) and goes on when `release` gets a value.
        Merge = Struct.new(:apart, :release, keyword_init: true) do
          delegate :thread, :pid, to: :apart
        end

        def merge_apart(hold: false, source: @source, target: @target)
          locked = Thread::Queue.new
          release = Thread::Queue.new
          precondition = if hold
            lambda do |_source, _target|
              locked << true
              waiting { release.pop(timeout: 15) }
              nil
            end
          end
          apart = apart do
            ::Books::Book::Merger.call(source: ::Books::Book.find(source.id), target: ::Books::Book.find(target.id), precondition: precondition)
          end
          assert waiting { locked.pop(timeout: 10) }, "the merge never locked the books" if hold
          Merge.new(apart: apart, release: release)
        end

        # Runs `hook` once, right after the statement that chooses the batch's
        # books and rows has run on this thread, then the block's own work
        # goes on.
        def after_choice(hook, every: false)
          after_statement(->(sql) { sql.include?("AS settled_book_id") }, hook, every: every) { yield }
        end

        # Stops this thread right after the first statement matching `pattern`
        # (with its transaction open, so its locks held) until `release` gets
        # a value.
        def pause_after(pattern, held, release, &work)
          after_statement(->(sql) { sql.match?(pattern) }, lambda {
            held << true
            waiting { release.pop(timeout: 15) }
          }, &work)
        end

        def after_statement(matches, hook, every: false)
          here = Thread.current
          fired = false
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
            next if (fired && !every) || !Thread.current.equal?(here) || !matches.call(payload[:sql])

            fired = true
            hook.call
          end
          value = yield
          assert fired, "the statement the test waits for never ran"
          value
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber)
        end

        # A transaction that runs the block and stays open until `release`
        # gets a value.
        Held = Struct.new(:apart, :release, keyword_init: true) do
          delegate :thread, :pid, to: :apart
        end

        def hold_apart(&work)
          ready = Thread::Queue.new
          release = Thread::Queue.new
          holder = apart do
            ActiveRecord::Base.transaction do
              work.call
              ready << true
              waiting { release.pop(timeout: 15) }
            end
          end
          assert waiting { ready.pop(timeout: 10) }, "the holder never got its lock"
          Held.new(apart: holder, release: release)
        end

        # Tells the queue each time a statement matching the pattern runs on
        # this thread, whether it succeeds or not.
        def tell_on(pattern, queue)
          here = Thread.current
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
            queue << true if Thread.current.equal?(here) && payload[:sql].match?(pattern)
          end
          yield
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber)
        end

        def apart(&work)
          pids = Thread::Queue.new
          thread = Thread.new do
            ActiveRecord::Base.connection_pool.with_connection do |connection|
              connection.execute("SET lock_timeout = '10s'")
              pids << connection.select_value("SELECT pg_backend_pid()")
              work.call
            end
          end
          thread.report_on_exception = false
          Apart.new(thread, waiting { pids.pop(timeout: 10) }).tap { |started| @apart << started }
        end

        def result_of(started)
          started = started.apart if started.respond_to?(:apart)
          assert waiting { started.thread.join(JOIN_SECONDS) }, "a thread did not finish"
          started.thread.value
        end

        def waiting(&block)
          ActiveSupport::Dependencies.interlock.permit_concurrent_loads(&block)
        end

        # True once the backend is waiting on a lock another transaction
        # holds. Asked on a connection of its own: the test's own connection
        # answers from a snapshot of pg_stat_activity that does not move. The
        # poll lets other threads load code (see #waiting); one that autoloads
        # while this thread is not in a permitted block waits for it.
        def waits_on_lock?(started)
          started = started.apart if started.respond_to?(:apart)
          config = ActiveRecord::Base.connection_db_config.configuration_hash
          watcher = PG.connect(host: config[:host], port: config[:port], user: config[:username], password: config[:password], dbname: config[:database])
          waiting do
            deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
            until Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
              return true if watcher.exec_params("SELECT wait_event_type = 'Lock' FROM pg_stat_activity WHERE pid = $1", [started.pid]).getvalue(0, 0) == "t"

              sleep 0.02
            end
            false
          end
        ensure
          watcher&.close
        end

        def cleanup
          user_ids = @users.map(&:id)
          import_ids = @imports.map(&:id)
          book_ids = (::Books::Book.where("title LIKE ?", "#{TITLE}%").pluck(:id) + @books.map(&:id)).uniq
          edition_ids = ::Books::GoodreadsEdition.where("title LIKE ?", "#{TITLE}%").pluck(:id)
          list_ids = ::UserList.where(user_id: user_ids).pluck(:id)
          steps = [
            -> { ::UserListItem.where(user_list_id: list_ids).delete_all },
            -> { ::UserListItem.where(listable_type: "Books::Book", listable_id: book_ids).delete_all },
            -> { ::Review.where(user_id: user_ids).delete_all },
            -> { ::Review.where(reviewable_type: "Books::Book", reviewable_id: book_ids).delete_all },
            -> { ::ReviewSummary.where(reviewable_type: "Books::Book", reviewable_id: book_ids).delete_all },
            -> { ::UserList.where(id: list_ids).delete_all },
            -> { ::Books::GoodreadsImportRecord.where(import_id: import_ids).delete_all },
            -> { ::Books::GoodreadsImportRow.where(import_id: import_ids).delete_all },
            -> { ::Books::GoodreadsEdition.where(id: edition_ids).delete_all },
            -> { ::MatchDecision.where(subject_type: "Books::GoodreadsEdition", subject_id: edition_ids).delete_all },
            -> { ::Books::GoodreadsImport.where(id: import_ids).delete_all },
            -> { ::AlternateTitle.where(titleable_type: "Books::Book", titleable_id: book_ids).delete_all },
            -> { ::BuyLink.where(purchasable_type: "Books::Book", purchasable_id: book_ids).delete_all },
            -> { ::RecordRedirect.where(item_type: "Books::Book", from_id: book_ids).delete_all },
            -> { ::SearchIndexRequest.where(parent_type: "Books::Book", parent_id: book_ids).delete_all },
            -> { ::Books::Book.where(id: book_ids).delete_all },
            -> { ::User.where(id: user_ids).delete_all }
          ]
          errors = steps.filter_map do |step|
            step.call
            nil
          rescue => e
            e
          end
          raise errors.first if errors.any?
        end
      end
    end
  end
end
