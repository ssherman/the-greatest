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
        def row(book, position: nil, number: @import.rows.count + 1, **attributes)
          edition = goodreads_edition(title: "#{book.title} #{number}", book: book, resolution: :matched, resolved_at: Time.current)
          positions = position ? {"to-read" => position} : {}
          @import.rows.create!({row_number: number, goodreads_edition: edition, exclusive_shelf: "to-read", shelf_positions: positions}.merge(attributes))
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

        test "a list where one of our items was moved to the top is left as it is" do
          row(@a, position: 3)
          row(@b, position: 2)
          row(@c, position: 1)
          write
          assert ::Services::UserLists::MoveItem.call(item: item_of(@c), to_position: 1).success?
          assert ::Services::UserLists::MoveItem.call(item: item_of(@b), to_position: 1).success?
          before = titles

          finish

          assert_equal before, titles
        end

        test "a list where an older item was moved below ours is left as it is" do
          add_as_member(@c)
          row(@a, position: 2)
          row(@b, position: 1)
          write
          assert ::Services::UserLists::MoveItem.call(item: item_of(@c), to_position: 3).success?
          before = titles

          finish

          assert_equal before, titles
        end

        test "a list where an item was removed and restored is left as it is" do
          row(@a, position: 3)
          row(@b, position: 2)
          row(@c, position: 1)
          write
          before = titles
          removed = item_of(@b)
          assert ::Services::UserLists::RemoveItem.call(item: removed).success?
          assert ::Services::UserLists::RestoreItem.call(user_list: list(:want_to_read), listable: @b, position: 2, completed_on: nil).success?
          after_restore = titles
          assert_equal before.map(&:first), after_restore.map(&:first)

          finish

          assert_equal after_restore, titles
        end

        test "a list in the right order is not written or touched" do
          row(@a, position: 1)
          row(@b, position: 2)
          write
          stamp = 1.day.ago.change(usec: 0)
          list(:want_to_read).update_columns(updated_at: stamp)

          finish

          assert_equal stamp, list(:want_to_read).reload.updated_at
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
          write
          finish
          after_first = titles
          stamp = 1.day.ago.change(usec: 0)
          list(:want_to_read).update_columns(updated_at: stamp)

          finish

          assert_equal after_first, titles
          assert_equal stamp, list(:want_to_read).reload.updated_at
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
          write
          before = titles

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
          write
          @import.update_columns(updated_at: 1.day.ago)
          stamp = @import.reload.updated_at

          finish

          assert_equal stamp, @import.reload.updated_at
        end

        test "a repeated call sees what the member did meanwhile, with the query cache on" do
          row(@a, position: 2)
          row(@b, position: 1)
          write

          ActiveRecord::Base.cache do
            assert list(:want_to_read).user_list_items.count == 2
            ActiveRecord::Base.lease_connection.raw_connection.exec("UPDATE user_list_items SET position = 1 WHERE id = #{item_of(@a).id}")
            ActiveRecord::Base.lease_connection.raw_connection.exec("UPDATE user_list_items SET position = 2 WHERE id = #{item_of(@b).id}")
            finish
          end

          assert_equal [[@a.id, 1], [@b.id, 2]], titles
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
      end
    end
  end
end
