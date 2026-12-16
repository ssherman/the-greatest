require "test_helper"

module Services
  module Books
    module GoodreadsImports
      class FinishLibraryTest < ActiveSupport::TestCase
        include GoodreadsImportHelper

        setup do
          @user = User.create!(email: "finisher@example.com", role: :user, email_verified: false)
          @import = ::Books::GoodreadsImport.create!(user: @user, status: :writing, created_at: Time.zone.local(2026, 9, 1, 12))
          @a = books_books(:war_and_peace)
          @b = books_books(:got)
          @c = books_books(:crime_and_punishment)
          ::Books::ReadingGoals::PurgeCachedPagesJob.stubs(:perform_async)
          ::Services::UserLists::EnsureDefaults.call(user: @user, domain: :books, existing: [])
        end

        def list(type)
          ::Books::UserList.find_by!(user: @user, list_type: type)
        end

        # A row on a to-read shelf at `position`, on an edition resolved to `book`.
        def row(book, position: nil, import: @import, number: import.rows.count + 1, **attributes)
          edition = goodreads_edition(title: "#{book.title} #{import.id} #{number}", book: book, resolution: :matched, resolved_at: Time.current)
          positions = position ? {"to-read" => position} : {}
          import.rows.create!({row_number: number, goodreads_edition: edition, exclusive_shelf: "to-read", shelf_positions: positions}.merge(attributes))
        end

        def write(limit: nil)
          WriteLibrary.call(import: @import, limit: limit)
        end

        def finish
          FinishLibrary.call(import: @import)
        end

        def titles
          list(:want_to_read).user_list_items.reload.order(:position).map { |item| [item.listable_id, item.position] }
        end

        def item_of(book)
          list(:want_to_read).user_list_items.find_by!(listable: book)
        end

        def add_as_member(book)
          assert ::Services::UserLists::AddItem.call(user_list: list(:want_to_read), listable: book).success?
        end

        # The member puts the list in their own order before the import comes.
        def hand_ordered_list
          older = [books_books(:clash), books_books(:of_mice_and_men)]
          older.each { |book| add_as_member(book) }
          assert ::Services::UserLists::MoveItem.call(item: item_of(older.last), to_position: 1).success?
          assert list(:want_to_read).manually_ordered
          older.reverse
        end

        test "items saved in the order the books settled end in shelf order" do
          row(@a, position: 3)
          row(@b, position: 1)
          row(@c, position: 2)
          write(limit: 1)
          write(limit: 1)
          write(limit: 1)
          assert_equal [[@a.id, 1], [@b.id, 2], [@c.id, 3]], titles

          finish

          assert_equal [[@b.id, 1], [@c.id, 2], [@a.id, 3]], titles
        end

        test "a book the member added between two batches keeps its place" do
          row(@a, position: 2)
          row(@b, position: 1)
          write(limit: 1)
          add_as_member(@c)
          write

          finish

          assert_equal [[@b.id, 1], [@c.id, 2], [@a.id, 3]], titles
        end

        # The member's own actions below go through the real services: MoveItem
        # sets the list's manually_ordered, RestoreItem undoes it.

        test "a list where one of our items was moved to the top is left as it is" do
          row(@a, position: 3)
          row(@b, position: 2)
          row(@c, position: 1)
          3.times { write(limit: 1) }
          assert ::Services::UserLists::MoveItem.call(item: item_of(@b), to_position: 1).success?
          before = titles
          assert_equal [@b.id, @a.id, @c.id], before.map(&:first)

          finish

          assert_equal before, titles
        end

        test "a list where an older item was moved below ours is left as it is" do
          add_as_member(@c)
          row(@a, position: 2)
          row(@b, position: 1)
          2.times { write(limit: 1) }
          assert ::Services::UserLists::MoveItem.call(item: item_of(@c), to_position: 3).success?
          before = titles
          assert_equal [@a.id, @b.id, @c.id], before.map(&:first)

          finish

          assert_equal before, titles
        end

        test "the member moving and then removing items leaves the list as they made it" do
          row(@a, position: 3)
          row(@b, position: 2)
          row(@c, position: 1)
          3.times { write(limit: 1) }
          assert ::Services::UserLists::MoveItem.call(item: item_of(@b), to_position: 1).success?
          assert ::Services::UserLists::RemoveItem.call(item: item_of(@a)).success?
          assert_equal [[@b.id, 1], [@c.id, 2]], titles

          finish

          assert_equal [[@b.id, 1], [@c.id, 2]], titles
        end

        test "an item removed and put back with RestoreItem keeps its place and does not stop the others being ordered" do
          row(@a, position: 3)
          row(@b, position: 2)
          row(@c, position: 1)
          3.times { write(limit: 1) }
          assert ::Services::UserLists::RemoveItem.call(item: item_of(@b)).success?
          assert ::Services::UserLists::RestoreItem.call(user_list: list(:want_to_read), listable: @b, position: 2, completed_on: nil).success?
          assert_equal [@a.id, @b.id, @c.id], titles.map(&:first)
          assert_equal false, list(:want_to_read).manually_ordered

          finish

          assert_equal [[@c.id, 1], [@b.id, 2], [@a.id, 3]], titles
        end

        # A list the member had put in their own order before the import came
        # cannot be told from a rearranged one by the flag: the ids decide.
        test "a list hand-ordered before the import is left alone when one of ours moved" do
          hand_ordered_list
          row(@a, position: 3)
          row(@b, position: 2)
          row(@c, position: 1)
          3.times { write(limit: 1) }
          assert ::Services::UserLists::MoveItem.call(item: item_of(@b), to_position: 1).success?
          before = titles

          finish

          assert_equal before, titles
        end

        test "a list hand-ordered before the import is left alone when ours were shuffled among themselves" do
          hand_ordered_list
          row(@a, position: 3)
          row(@b, position: 2)
          row(@c, position: 1)
          3.times { write(limit: 1) }
          assert ::Services::UserLists::MoveItem.call(item: item_of(@c), to_position: 3).success?
          before = titles
          assert_equal [@c.id, @a.id, @b.id], before.last(3).map(&:first)

          finish

          assert_equal before, titles
        end

        test "a list hand-ordered before the import is left alone when an older item moved below ours" do
          older = hand_ordered_list
          row(@a, position: 2)
          row(@b, position: 1)
          2.times { write(limit: 1) }
          assert ::Services::UserLists::MoveItem.call(item: item_of(older.first), to_position: titles.size).success?
          before = titles

          finish

          assert_equal before, titles
        end

        test "a list hand-ordered before the import and not touched since is put in shelf order" do
          hand_ordered_list
          row(@a, position: 3)
          row(@b, position: 2)
          row(@c, position: 1)
          3.times { write(limit: 1) }
          held = titles.last(3).map(&:last)

          finish

          assert_equal [@c.id, @b.id, @a.id], titles.last(3).map(&:first)
          assert_equal held, titles.last(3).map(&:last)
        end

        test "an import that recorded nothing about its lists follows the ids" do
          row(@a, position: 2)
          row(@b, position: 1)
          2.times { write(limit: 1) }
          assert ::Services::UserLists::MoveItem.call(item: item_of(@b), to_position: 1).success?
          list(:want_to_read).update_columns(manually_ordered: false)
          @import.update_columns(list_orders: {})
          before = titles

          finish

          assert_equal before, titles
        end

        test "the same list with the flag recorded off is ordered when the flag is off" do
          row(@a, position: 2)
          row(@b, position: 1)
          2.times { write(limit: 1) }
          assert ::Services::UserLists::MoveItem.call(item: item_of(@b), to_position: 1).success?
          list(:want_to_read).update_columns(manually_ordered: false)
          assert_equal({list(:want_to_read).id.to_s => false}, @import.reload.list_orders)

          finish

          assert_equal [[@b.id, 1], [@a.id, 2]], titles
        end

        test "an import that failed and was run again orders its items among the positions they hold, after another import's finish" do
          books = [@a, @b, @c, books_books(:clash), books_books(:of_mice_and_men), books_books(:cannery_row)]
          row(books[0], position: 4)
          write
          row(books[1], position: 3)
          write
          @import.update!(status: :failed)
          other = ::Books::GoodreadsImport.create!(user: @user, status: :writing)
          row(books[2], position: 2, import: other)
          WriteLibrary.call(import: other)
          row(books[3], position: 1, import: other)
          WriteLibrary.call(import: other)
          FinishLibrary.call(import: other)
          other.update!(status: :complete)
          @import.update!(status: :writing)
          row(books[4], position: 2)
          write
          row(books[5], position: 1)
          write

          finish

          assert_equal [books[5], books[4], books[3], books[2], books[1], books[0]].map(&:id), titles.map(&:first)
          assert_equal (1..6).to_a, titles.map(&:last)
        end

        test "a list put in order is touched but not marked manually ordered" do
          row(@a, position: 2)
          row(@b, position: 1)
          write(limit: 1)
          write(limit: 1)
          stamp = 1.day.ago.change(usec: 0)
          list(:want_to_read).update_columns(updated_at: stamp)

          finish

          assert_operator list(:want_to_read).reload.updated_at, :>, stamp
          assert_equal false, list(:want_to_read).manually_ordered
        end

        test "a second call changes nothing" do
          row(@a, position: 2)
          row(@b, position: 1)
          2.times { write(limit: 1) }
          finish
          after_first = titles
          stamp = 1.day.ago.change(usec: 0)
          list(:want_to_read).update_columns(updated_at: stamp)

          finish

          assert_equal after_first, titles
          assert_equal stamp, list(:want_to_read).reload.updated_at
        end

        test "the list's flag is recorded the first time the import writes to it, and cleared when the import is finished" do
          row(@a, position: 2)
          row(@b, position: 1)
          write(limit: 1)
          recorded = {list(:want_to_read).id.to_s => false}
          assert_equal recorded, @import.reload.list_orders
          assert ::Services::UserLists::MoveItem.call(item: item_of(@a), to_position: 1).success?
          write
          assert_equal recorded, @import.reload.list_orders

          finish

          assert_empty @import.reload.list_orders
        end

        test "an import run again orders only its new items" do
          row(@a, position: 3)
          row(@b, position: 2)
          write
          finish
          assert_equal [[@b.id, 1], [@a.id, 2]], titles
          row(@c, position: 1)
          write

          finish

          assert_equal [[@b.id, 1], [@a.id, 2], [@c.id, 3]], titles
        end

        test "the highest item id written is recorded, also for a list the member rearranged" do
          row(@a, position: 2)
          row(@b, position: 1)
          write
          assert ::Services::UserLists::MoveItem.call(item: item_of(@b), to_position: 1).success?
          assert ::Services::UserLists::MoveItem.call(item: item_of(@a), to_position: 1).success?
          highest = [item_of(@a).id, item_of(@b).id].max

          finish

          assert_equal highest, @import.reload.ordered_item_id
        end

        test "a book with no rows left to find sorts last, by id" do
          row(@a, position: 2)
          row(@b, position: 1)
          row(@c, position: 3)
          write
          # The edition now settles on another book: no row leads to @b's item.
          ::Books::GoodreadsEdition.where(book_id: @b.id).update_all(book_id: books_books(:clash).id)

          finish

          assert_equal [[@a.id, 1], [@c.id, 2], [@b.id, 3]], titles
        end

        test "two shelves that lead to one list use both their positions" do
          row(@a, exclusive_shelf: "read", shelves: %w[classics], shelf_positions: {"classics" => 5})
          write
          custom = ::Books::UserList.custom.find_by!(user: @user, name: "classics")
          custom.update!(name: "Favorites")
          row(@b, exclusive_shelf: "read", shelves: %w[classics favorites], shelf_positions: {"classics" => 9, "favorites" => 1})
          row(@c, exclusive_shelf: "read", shelves: %w[classics], shelf_positions: {"classics" => 2})
          write

          finish

          assert_equal [@b.id, @c.id, @a.id], custom.user_list_items.reload.order(:position).map(&:listable_id)
        end

        test "an item the import wrote on a list the member deleted is not a problem" do
          row(@a, shelves: %w[classics], shelf_positions: {"classics" => 2})
          row(@b, shelves: %w[classics], shelf_positions: {"classics" => 1})
          write
          ::Books::UserList.custom.find_by!(user: @user, name: "classics").destroy!

          assert finish.success?
        end

        test "a review written by a batch whose recalculation never ran has a right summary afterwards" do
          row(@a, exclusive_shelf: "read", rating: 4)
          row(@b, exclusive_shelf: "read", rating: 2)
          ::Services::Reviews::SummaryRecalculator.stubs(:recalculate)
          write
          ::Services::Reviews::SummaryRecalculator.unstub(:recalculate)
          ::ReviewSummary.where(reviewable: [@a, @b]).delete_all

          finish

          [@a, @b].each do |book|
            rated = ::Review.where(reviewable: book).where.not(rating: nil)
            summary = ::ReviewSummary.find_by!(reviewable: book)
            assert_equal [rated.count, rated.sum(:rating)], [summary.ratings_count, summary.ratings_sum]
          end
        end

        test "summaries are recalculated once per book with a recorded review, in book id order" do
          row(@b, exclusive_shelf: "read", rating: 2)
          row(@a, exclusive_shelf: "read", rating: 4)
          row(@a, exclusive_shelf: "read", rating: 5)
          row(@c, exclusive_shelf: "to-read")
          write
          order = sequence("recalculation")
          [@a, @b].sort_by(&:id).each do |book|
            ::Services::Reviews::SummaryRecalculator.expects(:recalculate).with("Books::Book", book.id).once.in_sequence(order)
          end

          finish
        end

        test "a rejected import, or one no longer writing, changes nothing" do
          row(@a, position: 2)
          row(@b, position: 1)
          unresolved = @import.rows.create!(row_number: 3, goodreads_edition: goodreads_edition(title: "Broken"), exclusive_shelf: "read")
          2.times { write(limit: 1) }
          before = titles
          assert_equal [@a.id, @b.id], before.map(&:first)

          @import.update!(review_status: :rejected)
          finish
          @import.update!(review_status: :pending, status: :complete)
          finish

          assert_equal before, titles
          assert unresolved.reload.pending?
          assert_nil @import.reload.ordered_item_id
        end

        test "finishing never changes the import's updated_at" do
          row(@a, position: 2)
          row(@b, position: 1)
          2.times { write(limit: 1) }
          @import.update_columns(updated_at: 1.day.ago)
          stamp = @import.reload.updated_at

          finish

          assert_equal stamp, @import.reload.updated_at
        end

        # Sidekiq runs a job inside the query cache, which another session's
        # commit does not clear: a call repeated inside one job reads afresh.
        test "a repeated call sees an edition settled meanwhile, with the query cache on" do
          waiting = goodreads_edition(title: "Waiting", verification: :pending)
          @import.rows.create!(row_number: 1, goodreads_edition: waiting, exclusive_shelf: "read")

          ActiveRecord::Base.cache do
            assert_equal true, finish.data[:finished]
            ActiveRecord::Base.lease_connection.raw_connection.exec(
              "UPDATE books_goodreads_editions SET book_id = #{@a.id}, resolution = #{::Books::GoodreadsEdition.resolutions.fetch(:matched)} WHERE id = #{waiting.id}"
            )
            assert_equal false, finish.data[:finished]
          end
        end

        test "a row whose edition got its book since the last save changes nothing and says the import is not finished" do
          row(@a, position: 2)
          row(@b, position: 1)
          2.times { write(limit: 1) }
          late = goodreads_edition(title: "Late")
          late_row = @import.rows.create!(row_number: 3, goodreads_edition: late, exclusive_shelf: "to-read")
          write
          late.update!(book: @c, resolution: :matched, resolved_at: Time.current)
          before = titles

          result = finish

          assert_equal false, result.data[:finished]
          assert_equal [before, nil, true], [titles, @import.reload.ordered_item_id, late_row.reload.pending?]
          assert_equal false, @import.list_orders.empty?

          write
          assert_equal true, finish.data[:finished]
          assert late_row.reload.applied?
          assert_equal [@b.id, @a.id, @c.id], titles.map(&:first)
          assert_empty @import.reload.list_orders
        end

        test "a row whose edition was parked since the last save changes nothing and says the import is not finished" do
          late = goodreads_edition(title: "Late")
          late_row = @import.rows.create!(row_number: 1, goodreads_edition: late, exclusive_shelf: "read")
          write
          late.update!(resolution: :parked, verification: :not_found, resolved_at: Time.current)

          assert_equal false, finish.data[:finished]
          assert late_row.reload.pending?

          write
          assert_equal "parked", late_row.reload.outcome
          assert_equal true, finish.data[:finished]
        end

        test "an edition still waiting on Goodreads is left pending and does not hold the import" do
          waiting = goodreads_edition(title: "Waiting", verification: :pending)
          waiting_row = @import.rows.create!(row_number: 1, goodreads_edition: waiting, exclusive_shelf: "read")
          parked_waiting = goodreads_edition(title: "Parked and waiting", resolution: :parked, verification: :pending, resolved_at: Time.current)
          parked_row = @import.rows.create!(row_number: 2, goodreads_edition: parked_waiting, exclusive_shelf: "read")

          assert_equal true, finish.data[:finished]
          assert_equal %w[pending pending], [waiting_row.reload.outcome, parked_row.reload.outcome]
        end

        test "a rejected import, or one no longer writing, says it is finished" do
          late = goodreads_edition(title: "Late", book: @a, resolution: :matched, resolved_at: Time.current)
          @import.rows.create!(row_number: 1, goodreads_edition: late, exclusive_shelf: "read")

          @import.update!(review_status: :rejected)
          assert_equal true, finish.data[:finished]
          @import.update!(review_status: :pending, status: :complete)
          assert_equal true, finish.data[:finished]
        end

        test "lists of an import written before shelves recorded their lists are found by name" do
          row(@a, shelves: %w[classics], shelf_positions: {"classics" => 2})
          row(@b, shelves: %w[classics], shelf_positions: {"classics" => 1})
          2.times { write(limit: 1) }
          @import.update_columns(shelf_lists: {})

          finish

          classics = ::Books::UserList.custom.find_by!(user: @user, name: "classics")
          assert_equal [@b.id, @a.id], classics.user_list_items.reload.order(:position).map(&:listable_id)
        end

        test "the positions are read with a lock, so a renumbering cannot land before the write" do
          row(@a, position: 2)
          row(@b, position: 1)
          2.times { write(limit: 1) }
          reads = []
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
            reads << payload[:sql] if payload[:sql].include?('"user_list_items"."position"') && payload[:sql].start_with?("SELECT")
          end

          finish

          assert reads.any?
          assert reads.all? { |sql| sql.include?("FOR UPDATE") }, reads.inspect
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
        end

        test "a book whose review was replaced by one that could not be written is recalculated" do
          ::Review.where(reviewable: @a).delete_all
          ::ReviewSummary.where(reviewable: @a).delete_all
          row(@a, exclusive_shelf: "read", review_body: "Good")
          write
          assert_equal 1, ::ReviewSummary.find_by!(reviewable: @a).text_reviews_count
          row(@a, exclusive_shelf: "read", rating: 5, review_body: "x" * (::Review::MAX_BODY_LENGTH + 1))
          ::Services::Reviews::SummaryRecalculator.stubs(:recalculate)
          write
          ::Services::Reviews::SummaryRecalculator.unstub(:recalculate)
          assert_not ::Review.exists?(reviewable: @a)

          finish

          assert_nil ::ReviewSummary.find_by(reviewable: @a)
        end

        test "an edition with no answer is left unchecked, keeping its error" do
          unresolved = goodreads_edition(title: "Broken")
          unchecked_row = @import.rows.create!(row_number: 1, goodreads_edition: unresolved, exclusive_shelf: "read",
            error: "resolution failed: Timeout")

          finish

          assert_equal ["unchecked", "could not be checked with Goodreads", "resolution failed: Timeout"],
            [unchecked_row.reload.outcome, unchecked_row.outcome_detail, unchecked_row.error]
        end

        test "a row whose match failed is left unchecked as could not be matched, not as unchecked with Goodreads" do
          edition = goodreads_edition(title: "Never Matched")
          failed = @import.rows.create!(row_number: 1, goodreads_edition: edition, exclusive_shelf: "read",
            error: "resolution failed: Timeout", match_failures: 2)

          finish

          assert_equal ["unchecked", "could not be matched", "resolution failed: Timeout"],
            [failed.reload.outcome, failed.outcome_detail, failed.error]
        end

        test "a row whose edition gets its book while the unchecked rows are settled changes nothing and says the import is not finished" do
          row(@a, position: 2)
          write
          late = goodreads_edition(title: "Late")
          late_row = @import.rows.create!(row_number: 2, goodreads_edition: late, exclusive_shelf: "to-read")
          book = @c
          racing = Class.new(FinishLibrary) do
            define_method(:settle_unchecked_rows) do
              late.update!(book: book, resolution: :matched, resolved_at: Time.current)
              super()
            end
          end
          result = racing.call(import: @import)

          assert_equal false, result.data[:finished]
          assert_equal [true, false], [late_row.reload.pending?, @import.reload.list_orders.empty?]

          # In life the other session's update is committed and stays; the hook
          # ran in this transaction and went with it.
          late.reload.update!(book: book, resolution: :matched, resolved_at: Time.current)
          write
          assert_equal true, finish.data[:finished]
          assert_equal "applied", late_row.reload.outcome
        end

        test "the positions are read in the order a renumbering walks the list, position and then id" do
          row(@a, position: 2)
          row(@b, position: 1)
          2.times { write(limit: 1) }
          reads = []
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
            reads << payload[:sql] if payload[:sql].include?('"user_list_items"."position"') && payload[:sql].start_with?("SELECT")
          end

          finish

          assert reads.any?
          assert reads.all? { |sql| sql.include?('ORDER BY "user_list_items"."position" ASC, "user_list_items"."id" ASC') }, reads.inspect
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
        end
      end
    end
  end
end
