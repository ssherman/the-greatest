require "test_helper"

module Services
  module Books
    module GoodreadsImports
      class WriteLibraryTest < ActiveSupport::TestCase
        include GoodreadsImportHelper

        setup do
          @user = User.create!(email: "writer@example.com", role: :user, email_verified: false)
          @import = ::Books::GoodreadsImport.create!(user: @user, status: :writing, created_at: Time.zone.local(2026, 9, 1, 12))
          @book = books_books(:war_and_peace)
          @other = books_books(:got)
          ::Books::ReadingGoals::PurgeCachedPagesJob.stubs(:perform_async)
        end

        def list(type)
          ::Books::UserList.find_by!(user: @user, list_type: type)
        end

        def custom(name)
          ::Books::UserList.custom.find_by!(user: @user, name: name)
        end

        # A row on an edition resolved to `book`.
        def row(book, number: @import.rows.count + 1, **attributes)
          edition = goodreads_edition(title: "#{book.title} #{number}", book: book, resolution: :matched, resolved_at: Time.current)
          @import.rows.create!({row_number: number, goodreads_edition: edition, exclusive_shelf: "read"}.merge(attributes))
        end

        def items(user_list)
          user_list.user_list_items.reload.map { |item| [item.listable_id, item.position] }
        end

        test "the locks are taken in one order: the import, the books by id, then the member" do
          later = row(@other, exclusive_shelf: "to-read")
          first = row(@book, exclusive_shelf: "read")
          statements = []
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] }

          WriteLibrary.call(import: @import)

          import_lock = statements.index { |sql| sql.include?('FROM "books_goodreads_imports"') && sql.include?("FOR NO KEY UPDATE") }
          books_lock = statements.index { |sql| sql.include?('FROM "books_books"') && sql.include?('ORDER BY "books_books"."id" ASC FOR KEY SHARE') }
          user_lock = statements.index { |sql| sql.include?('FROM "users"') && sql.include?("FOR UPDATE") }
          assert import_lock && books_lock && user_lock
          assert_operator import_lock, :<, books_lock
          assert_operator books_lock, :<, user_lock
          assert first.reload.applied? && later.reload.applied?
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber)
        end

        test "with nothing to write the member is not locked and no book is" do
          statements = []
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] }

          assert_equal 0, WriteLibrary.call(import: @import).data[:books]

          assert statements.none? { |sql| sql.include?('FROM "users"') && sql.include?("FOR UPDATE") }
          assert statements.none? { |sql| sql.include?("FOR KEY SHARE") }
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber)
        end

        test "a shelf with no name once hyphens become spaces is ignored, the others are still written" do
          row(@book, shelves: ["-", "--", "classics"])

          assert_nothing_raised { WriteLibrary.call(import: @import) }

          assert_equal ["classics"], ::Books::UserList.custom.where(user: @user).pluck(:name).map(&:downcase)
        end

        test "exclusive shelves map to the default lists" do
          row(@book, exclusive_shelf: "read", date_read: Date.new(2024, 5, 3))
          row(@other, exclusive_shelf: "to-read")

          WriteLibrary.call(import: @import)

          read_item = list(:read).user_list_items.sole
          assert_equal [@book.id, Date.new(2024, 5, 3)], [read_item.listable_id, read_item.completed_on]
          assert_equal [@other.id], list(:want_to_read).user_list_items.map(&:listable_id)
        end

        test "a read book with no Date Read is never dated today" do
          row(@book, exclusive_shelf: "read", date_read: nil)

          WriteLibrary.call(import: @import)

          assert_nil list(:read).user_list_items.sole.completed_on
        end

        test "currently-reading goes to reading" do
          row(@book, exclusive_shelf: "currently-reading")

          WriteLibrary.call(import: @import)

          assert_equal [@book.id], list(:reading).user_list_items.map(&:listable_id)
        end

        test "reading a book removes it from the reading list" do
          ::Services::UserLists::EnsureDefaults.call(user: @user, domain: :books, existing: [])
          list(:reading).user_list_items.create!(listable: @book)
          row(@book, exclusive_shelf: "read")

          WriteLibrary.call(import: @import)

          assert_empty list(:reading).user_list_items.reload
          assert_equal [@book.id], list(:read).user_list_items.map(&:listable_id)
        end

        test "read wins over currently-reading for the same book" do
          row(@book, exclusive_shelf: "currently-reading")
          row(@book, exclusive_shelf: "read", date_read: Date.new(2023, 1, 2))
          row(@book, exclusive_shelf: "read", date_read: Date.new(2024, 6, 7))

          WriteLibrary.call(import: @import)

          assert_empty list(:reading).user_list_items
          assert_equal Date.new(2024, 6, 7), list(:read).user_list_items.sole.completed_on
        end

        test "other shelves become custom lists, matched case-insensitively, with hyphens as spaces" do
          ::Books::UserList.create!(user: @user, list_type: :custom, name: "Science Fiction")
          row(@book, exclusive_shelf: "read", shelves: %w[science-fiction did-not-finish read])

          WriteLibrary.call(import: @import)

          assert_equal [@book.id], custom("Science Fiction").user_list_items.map(&:listable_id)
          assert_equal [@book.id], custom("did not finish").user_list_items.map(&:listable_id)
          assert_equal 1, ::Books::UserList.custom.where(user: @user).where("lower(name) = ?", "science fiction").count
        end

        test "a custom exclusive shelf becomes a custom list" do
          row(@book, exclusive_shelf: "abandoned")

          WriteLibrary.call(import: @import)

          assert_equal [@book.id], custom("abandoned").user_list_items.map(&:listable_id)
        end

        test "a favorites shelf is a custom list, never the favorites list" do
          row(@book, exclusive_shelf: "read", shelves: %w[favorites])

          WriteLibrary.call(import: @import)

          assert_equal [@book.id], custom("favorites").user_list_items.map(&:listable_id)
          assert_empty list(:favorites).user_list_items
        end

        test "new items follow shelf positions and append after existing items" do
          ::Services::UserLists::EnsureDefaults.call(user: @user, domain: :books, existing: [])
          kept = books_books(:crime_and_punishment)
          list(:want_to_read).user_list_items.create!(listable: kept)
          row(@book, exclusive_shelf: "to-read", shelf_positions: {"to-read" => 9})
          row(@other, exclusive_shelf: "to-read", shelf_positions: {"to-read" => 2})

          WriteLibrary.call(import: @import)

          assert_equal [[kept.id, 1], [@other.id, 2], [@book.id, 3]], items(list(:want_to_read)).sort_by(&:last)
        end

        test "a new item's created_at is Date Added, else the import time" do
          row(@book, exclusive_shelf: "to-read", date_added: Date.new(2020, 3, 4))
          row(@other, exclusive_shelf: "to-read")

          WriteLibrary.call(import: @import)

          created = list(:want_to_read).user_list_items.to_h { |item| [item.listable_id, item.created_at] }
          assert_equal Date.new(2020, 3, 4), created[@book.id].to_date
          assert_equal @import.created_at, created[@other.id]
        end

        test "an existing item is not moved; only a blank completed_on is filled" do
          ::Services::UserLists::EnsureDefaults.call(user: @user, domain: :books, existing: [])
          dated = list(:read).user_list_items.create!(listable: @other, completed_on: Date.new(2019, 1, 1))
          blank = list(:read).user_list_items.create!(listable: @book)
          row(@other, exclusive_shelf: "read", date_read: Date.new(2024, 1, 1))
          row(@book, exclusive_shelf: "read", date_read: Date.new(2024, 2, 2))

          WriteLibrary.call(import: @import)

          assert_equal [Date.new(2019, 1, 1), 1], [dated.reload.completed_on, dated.position]
          assert_equal [Date.new(2024, 2, 2), 2], [blank.reload.completed_on, blank.position]
        end

        test "a row records the list items it wrote" do
          written = row(@book, exclusive_shelf: "read", shelves: %w[classics])

          WriteLibrary.call(import: @import)

          ids = ::UserListItem.where(listable: @book, user_list: ::Books::UserList.where(user: @user)).pluck(:id)
          assert_equal ids.sort, written.reload.applied["list_item_ids"].sort
          assert written.applied?
        end

        test "running the same import twice changes nothing" do
          row(@book, exclusive_shelf: "read", date_read: Date.new(2024, 5, 3), shelves: %w[classics])
          WriteLibrary.call(import: @import)
          @import.update!(status: :complete)
          before = ::UserListItem.where(user_list: ::Books::UserList.where(user: @user)).order(:id)
            .pluck(:id, :user_list_id, :position, :completed_on)

          again = ::Books::GoodreadsImport.create!(user: @user, status: :writing)
          edition = @import.rows.first.goodreads_edition
          again.rows.create!(row_number: 1, goodreads_edition: edition, exclusive_shelf: "read",
            date_read: Date.new(2024, 5, 3), shelves: %w[classics])
          WriteLibrary.call(import: again)

          assert_equal before, ::UserListItem.where(user_list: ::Books::UserList.where(user: @user)).order(:id)
            .pluck(:id, :user_list_id, :position, :completed_on)
          assert_equal ["skipped", WriteLibrary::SKIPPED_DETAIL], [again.rows.sole.outcome, again.rows.sole.outcome_detail]
          assert_equal 1, again.reload.skipped_count
        end

        test "a parked edition's rows are parked" do
          parked = goodreads_edition(title: "Invented", resolution: :parked, verification: :not_found, resolved_at: Time.current)
          parked_row = @import.rows.create!(row_number: 1, goodreads_edition: parked, exclusive_shelf: "read")

          WriteLibrary.call(import: @import)

          assert_equal ["parked", "not found on Goodreads"], [parked_row.reload.outcome, parked_row.outcome_detail]
        end

        test "a completion date purges the user's goal pages" do
          ::Services::Books::ReadingGoals::DestructionInvalidator.expects(:for_user).with(user: @user).returns(["https://b/reading_goals/1"])
          ::Books::ReadingGoals::PurgeCachedPagesJob.expects(:perform_async).with("books", ["https://b/reading_goals/1"])
          row(@book, exclusive_shelf: "read", date_read: Date.new(2024, 5, 3))

          WriteLibrary.call(import: @import)
        end

        test "no completion date purges nothing" do
          ::Services::Books::ReadingGoals::DestructionInvalidator.expects(:for_user).never
          row(@book, exclusive_shelf: "to-read")

          WriteLibrary.call(import: @import)
        end

        test "an import rejected or no longer writing writes nothing" do
          written = row(@book, exclusive_shelf: "read", rating: 4)
          @import.update!(status: :failed, review_status: :rejected)

          WriteLibrary.call(import: @import)

          assert_empty ::UserListItem.where(listable: @book, user_list: ::Books::UserList.where(user: @user))
          assert_not ::Review.exists?(user: @user, reviewable: @book)
          assert written.reload.pending?
        end

        test "a rating with text becomes a review, Goodreads breaks as newlines" do
          winner = row(@book, rating: 4, review_body: "Long.<br/><br/>Worth it.", date_read: Date.new(2024, 5, 3))

          WriteLibrary.call(import: @import)

          review = ::Review.find_by!(user: @user, reviewable: @book)
          assert_equal [4, "Long.\n\nWorth it."], [review.rating, review.body]
          assert_equal Date.new(2024, 5, 3), review.created_at.to_date
          assert_equal review.id, winner.reload.applied["review_id"]
        end

        test "rating 0 with text is an unrated review; rating 0 and no text is nothing" do
          row(@book, rating: 0, review_body: "No stars from me.")
          row(@other, rating: 0, review_body: nil)

          WriteLibrary.call(import: @import)

          assert_nil ::Review.find_by!(user: @user, reviewable: @book).rating
          assert_not ::Review.exists?(user: @user, reviewable: @other)
        end

        test "an existing review is left untouched" do
          existing = ::Review.create!(user: @user, reviewable: @book, rating: 2, body: "Mine.")
          row(@book, rating: 5, review_body: "Imported.")

          WriteLibrary.call(import: @import)

          assert_equal [2, "Mine."], [existing.reload.rating, existing.body]
        end

        test "two rows for one book: the rated row, then the latest read, then the lowest row number wins" do
          row(@book, number: 1, rating: 0, review_body: "Text only.", date_read: Date.new(2025, 1, 1))
          row(@book, number: 2, rating: 3, review_body: "Older.", date_read: Date.new(2020, 1, 1))
          row(@book, number: 3, rating: 5, review_body: "Newer.", date_read: Date.new(2022, 1, 1))
          row(@other, number: 4, rating: 4, review_body: "First.")
          row(@other, number: 5, rating: 2, review_body: "Second.")

          WriteLibrary.call(import: @import)

          assert_equal "Newer.", ::Review.find_by!(user: @user, reviewable: @book).body
          assert_equal "First.", ::Review.find_by!(user: @user, reviewable: @other).body
        end

        test "a review that fails validation is not written; the row says why and keeps its list items" do
          long = row(@book, rating: 5, review_body: "x" * (::Review::MAX_BODY_LENGTH + 1))

          WriteLibrary.call(import: @import)

          assert_not ::Review.exists?(user: @user, reviewable: @book)
          assert_match(/review not imported/, long.reload.error)
          assert long.applied?
        end

        test "summaries are recalculated once per reviewed book, not per review callback" do
          row(@book, rating: 4)
          row(@book, rating: 2)
          ::Services::Reviews::SummaryRecalculator.expects(:recalculate).with("Books::Book", @book.id).once

          WriteLibrary.call(import: @import)
        end

        test "a row that only wrote a review is applied" do
          ::Services::UserLists::EnsureDefaults.call(user: @user, domain: :books, existing: [])
          list(:read).user_list_items.create!(listable: @book)
          reviewed = row(@book, rating: 4)

          WriteLibrary.call(import: @import)

          assert reviewed.reload.applied?
          assert_equal [], Array(reviewed.applied["list_item_ids"])
        end

        test "a quarter-star rating becomes a review, not an unrated row" do
          row(@book, rating: BigDecimal("0.25"))
          row(@other, rating: BigDecimal("3.75"), review_body: "Nearly.")

          WriteLibrary.call(import: @import)

          assert_equal BigDecimal("0.25"), ::Review.find_by!(user: @user, reviewable: @book).rating
          assert_equal BigDecimal("3.75"), ::Review.find_by!(user: @user, reviewable: @other).rating
        end

        test "a rated row beats a text-only row even when the rating is under one" do
          row(@book, number: 1, rating: 0, review_body: "Text only.", date_read: Date.new(2025, 1, 1))
          row(@book, number: 2, rating: BigDecimal("0.5"), review_body: "Half a star.", date_read: Date.new(2020, 1, 1))

          WriteLibrary.call(import: @import)

          assert_equal [BigDecimal("0.5"), "Half a star."], ::Review.find_by!(user: @user, reviewable: @book).then { |r| [r.rating, r.body] }
        end

        # A member who is there while the import saves a book more than once:
        # what the import wrote and the member then changed stays as it is.
        def save
          WriteLibrary.call(import: @import)
        end

        def only_item(user_list, book)
          user_list.user_list_items.reload.find_by(listable: book)
        end

        test "an item the member removed is not added back" do
          row(@book, exclusive_shelf: "to-read", shelves: %w[classics])
          save
          list(:want_to_read).user_list_items.sole.destroy!
          custom("classics").user_list_items.sole.destroy!
          row(@book, exclusive_shelf: "to-read", shelves: %w[classics])
          save

          assert_empty list(:want_to_read).user_list_items.reload
          assert_empty custom("classics").user_list_items.reload
        end

        test "a date the member changed is kept; one the import gave is moved to the later read date" do
          row(@book, exclusive_shelf: "read", date_read: Date.new(2024, 1, 1))
          row(@other, exclusive_shelf: "read", date_read: Date.new(2024, 1, 1))
          save
          only_item(list(:read), @book).update!(completed_on: Date.new(2023, 3, 3))
          row(@book, exclusive_shelf: "read", date_read: Date.new(2025, 2, 2))
          row(@other, exclusive_shelf: "read", date_read: Date.new(2025, 2, 2))
          save

          assert_equal Date.new(2023, 3, 3), only_item(list(:read), @book).completed_on
          assert_equal Date.new(2025, 2, 2), only_item(list(:read), @other).completed_on
        end

        test "a date the member already had is not ours to move" do
          ::Services::UserLists::EnsureDefaults.call(user: @user, domain: :books, existing: [])
          item = list(:read).user_list_items.create!(listable: @book, completed_on: Date.new(2024, 1, 1))
          row(@book, exclusive_shelf: "read", date_read: Date.new(2024, 1, 1))
          save
          row(@book, exclusive_shelf: "read", date_read: Date.new(2025, 1, 1))
          save

          assert_equal Date.new(2024, 1, 1), item.reload.completed_on
        end

        test "a blank date the import filled follows later rows; one the member changed does not" do
          ::Services::UserLists::EnsureDefaults.call(user: @user, domain: :books, existing: [])
          filled = list(:read).user_list_items.create!(listable: @book)
          changed = list(:read).user_list_items.create!(listable: @other)
          row(@book, exclusive_shelf: "read", date_read: Date.new(2024, 1, 1))
          row(@other, exclusive_shelf: "read", date_read: Date.new(2024, 1, 1))
          save
          changed.update!(completed_on: Date.new(2020, 5, 5))
          row(@book, exclusive_shelf: "read", date_read: Date.new(2025, 1, 1))
          row(@other, exclusive_shelf: "read", date_read: Date.new(2025, 1, 1))
          save

          assert_equal Date.new(2025, 1, 1), filled.reload.completed_on
          assert_equal Date.new(2020, 5, 5), changed.reload.completed_on
        end

        test "an earlier date added moves the created_at of the item the import wrote" do
          row(@book, exclusive_shelf: "to-read", date_added: Date.new(2022, 1, 1))
          save
          row(@book, exclusive_shelf: "to-read", date_added: Date.new(2020, 1, 1))
          save

          assert_equal Date.new(2020, 1, 1), only_item(list(:want_to_read), @book).created_at.to_date
        end

        test "a review the import wrote and the member left is replaced in place; an edited one is kept" do
          row(@book, rating: 3, review_body: "First.", date_read: Date.new(2020, 1, 1))
          row(@other, rating: 3, review_body: "First.", date_read: Date.new(2020, 1, 1))
          save
          untouched = ::Review.find_by!(user: @user, reviewable: @book)
          edited = ::Review.find_by!(user: @user, reviewable: @other)
          edited.update!(body: "My own words.")
          second = row(@book, rating: 5, review_body: "Second.", date_read: Date.new(2022, 1, 1))
          row(@other, rating: 5, review_body: "Second.", date_read: Date.new(2022, 1, 1))
          save

          replaced = ::Review.find_by!(user: @user, reviewable: @book)
          assert_equal [untouched.id, 5, "Second.", untouched.id], [replaced.id, replaced.rating.to_i, replaced.body, second.reload.applied["review_id"]]
          assert_equal [edited.id, "My own words."], [::Review.find_by!(user: @user, reviewable: @other).id, edited.reload.body]
        end

        test "a review the member deleted is not written again" do
          row(@book, rating: 3, review_body: "First.", date_read: Date.new(2020, 1, 1))
          save
          ::Review.find_by!(user: @user, reviewable: @book).destroy!
          row(@book, rating: 5, review_body: "Second.", date_read: Date.new(2022, 1, 1))
          save

          assert_not ::Review.exists?(user: @user, reviewable: @book)
        end

        test "a replaced review that the new winner cannot make is deleted, and the winner says why" do
          first = row(@book, rating: 3, review_body: "First.", date_read: Date.new(2020, 1, 1))
          save
          long = row(@book, rating: 5, review_body: "x" * (::Review::MAX_BODY_LENGTH + 1), date_read: Date.new(2022, 1, 1))
          save

          assert_not ::Review.exists?(user: @user, reviewable: @book)
          assert_match(/review not imported/, long.reload.error)
          assert_nil first.reload.applied["review_id"]
        end

        test "a book put back on reading after a saved read row stays there" do
          row(@book, exclusive_shelf: "read")
          save
          list(:reading).user_list_items.create!(listable: @book)
          row(@book, exclusive_shelf: "read")
          save

          assert_equal [@book.id], list(:reading).user_list_items.reload.map(&:listable_id)
        end

        test "the first read row takes the book off the reading item the import wrote" do
          reading = row(@book, exclusive_shelf: "currently-reading")
          save
          row(@book, exclusive_shelf: "read")
          save

          assert_empty list(:reading).user_list_items.reload
          assert_nil reading.reload.applied["list_item_ids"]
          assert_equal "applied", reading.outcome
        end

        test "a list the member renamed receives the next book on its shelf, and no second list appears" do
          row(@book, exclusive_shelf: "read", shelves: %w[classics])
          save
          custom("classics").update!(name: "The Canon")
          row(@other, exclusive_shelf: "read", shelves: %w[classics])
          save

          assert_equal [@book.id, @other.id].sort, custom("The Canon").user_list_items.map(&:listable_id).sort
          assert_equal 1, ::Books::UserList.custom.where(user: @user).count
        end

        test "a list the member deleted is not made again, and the next book still lands on its other lists" do
          row(@book, exclusive_shelf: "read", shelves: %w[classics])
          save
          custom("classics").destroy!
          second = row(@other, exclusive_shelf: "to-read", shelves: %w[classics])
          save

          assert_equal 0, ::Books::UserList.custom.where(user: @user).count
          assert_equal "applied", second.reload.outcome
          assert_equal [@other.id], list(:want_to_read).user_list_items.map(&:listable_id)
        end

        test "a list the member deleted leaves a book with nothing else to write skipped" do
          row(@book, exclusive_shelf: "abandoned")
          save
          custom("abandoned").destroy!
          second = row(@other, exclusive_shelf: "abandoned")
          save

          assert_equal 0, ::Books::UserList.custom.where(user: @user).count
          assert_equal ["skipped", WriteLibrary::SKIPPED_DETAIL], [second.reload.outcome, second.outcome_detail]
        end

        test "two books merged between saves leave one item and one review" do
          other = @other
          row(@book, exclusive_shelf: "read", rating: 4, review_body: "One.")
          row(other, exclusive_shelf: "read", rating: 5, review_body: "Two.")
          save
          ::Books::Book::Merger.call(source: other, target: @book)
          row(@book, exclusive_shelf: "read", rating: 5, review_body: "Three.", date_read: Date.new(2024, 1, 1))
          save

          assert_equal [@book.id], list(:read).user_list_items.reload.map(&:listable_id)
          assert_equal 1, ::Review.where(user: @user).count
        end

        test "rows saved before shelf lists were recorded make no list or item twice" do
          row(@book, exclusive_shelf: "read", shelves: %w[classics])
          save
          @import.update_columns(shelf_lists: {})
          row(@book, exclusive_shelf: "read", shelves: %w[classics])
          save

          assert_equal 1, ::Books::UserList.custom.where(user: @user).count
          assert_equal 1, custom("classics").user_list_items.count
        end

        test "an old import whose shelf list the member deleted does not bring it back for the same book" do
          row(@book, exclusive_shelf: "read", shelves: %w[classics])
          save
          @import.update_columns(shelf_lists: {})
          custom("classics").destroy!
          row(@book, exclusive_shelf: "read", shelves: %w[classics])
          save

          assert_equal 0, ::Books::UserList.custom.where(user: @user).count
        end

        test "one book on sci-fi and sci fi has one item and leaves no gap" do
          row(@book, exclusive_shelf: "read", shelves: ["sci-fi", "sci fi"], shelf_positions: {"sci-fi" => 5, "sci fi" => 1})
          row(@other, exclusive_shelf: "read", shelves: ["sci-fi"], shelf_positions: {"sci-fi" => 2})
          save

          assert_equal [[@book.id, 1], [@other.id, 2]], items(custom("sci fi")).sort_by(&:last)
        end

        test "a save with a limit takes the books with the lowest row numbers and says how many it took" do
          row(@book, exclusive_shelf: "to-read")
          row(@other, exclusive_shelf: "to-read")

          first = WriteLibrary.call(import: @import, limit: 1)
          assert_equal [1, [@book.id]], [first.data[:books], list(:want_to_read).user_list_items.reload.map(&:listable_id)]
          second = WriteLibrary.call(import: @import, limit: 1)
          assert_equal 1, second.data[:books]
          assert_equal 0, WriteLibrary.call(import: @import, limit: 1).data[:books]
        end

        test "an import that is resolving, verifying or queued is written; one that is done is not" do
          {resolving: 1, verifying: 1, queued: 1, complete: 0, failed: 0}.each do |status, expected|
            user = User.create!(email: "#{status}@example.com", role: :user, email_verified: false)
            import = ::Books::GoodreadsImport.create!(user: user, status: status)
            edition = goodreads_edition(title: "#{status} book", book: @book, resolution: :matched, resolved_at: Time.current)
            import.rows.create!(row_number: 1, goodreads_edition: edition, exclusive_shelf: "to-read")

            result = WriteLibrary.call(import: import)

            assert_equal expected, result.data[:books], status.to_s
            assert_equal expected, ::UserListItem.where(user_list: ::Books::UserList.where(user: user), listable: @book).count, status.to_s
          end
        end

        test "the first write to a list records whether the member had ordered it by hand, and later writes keep it" do
          ::Services::UserLists::EnsureDefaults.call(user: @user, domain: :books, existing: [])
          list(:want_to_read).update_columns(manually_ordered: true)
          row(@book, exclusive_shelf: "to-read")
          row(@other, exclusive_shelf: "read")
          WriteLibrary.call(import: @import, limit: 1)
          recorded = {list(:want_to_read).id.to_s => true}
          assert_equal recorded, @import.reload.list_orders

          list(:want_to_read).update_columns(manually_ordered: false)
          row(books_books(:crime_and_punishment), exclusive_shelf: "to-read")
          WriteLibrary.call(import: @import)

          assert_equal recorded.merge(list(:read).id.to_s => false), @import.reload.list_orders
        end

        test "saving never changes the import's updated_at" do
          row(@book, exclusive_shelf: "to-read", shelves: %w[classics])
          @import.update_columns(updated_at: 1.day.ago)
          stamp = @import.reload.updated_at

          save

          assert_equal stamp, @import.reload.updated_at
          assert_equal "classics", @import.shelf_lists.keys.sole
          assert_equal true, @import.shelf_lists["classics"]["created"]
        end

        test "a parked edition's rows are parked on every call, even when no book is ready" do
          parked = goodreads_edition(title: "Invented", resolution: :parked, verification: :not_found, resolved_at: Time.current)
          parked_row = @import.rows.create!(row_number: 1, goodreads_edition: parked, exclusive_shelf: "read")
          @import.update!(status: :resolving)

          assert_equal 0, save.data[:books]
          assert_equal "parked", parked_row.reload.outcome
        end

        test "a row whose edition has no answer is left alone unless the import is writing" do
          unresolved = goodreads_edition(title: "Broken")
          waiting = @import.rows.create!(row_number: 1, goodreads_edition: unresolved, exclusive_shelf: "read")
          @import.update!(status: :resolving)

          save

          assert waiting.reload.pending?
        end

        # Review round: the cases a throwaway test found.
        test "a custom shelf that spells a default one with stray hyphens is a custom list, not the default" do
          first = row(@book, exclusive_shelf: "to-read", shelves: %w[read-], date_read: Date.new(2020, 1, 1))
          second = row(@other, exclusive_shelf: "currently-reading", shelves: %w[-read])
          save

          assert_equal [@book.id, @other.id].sort, custom("read").user_list_items.map(&:listable_id).sort
          assert_empty list(:read).user_list_items.reload
          assert_equal [@book.id], list(:want_to_read).user_list_items.map(&:listable_id)
          assert_equal [@other.id], list(:reading).user_list_items.map(&:listable_id)
          assert_equal %w[applied applied], [first.reload.outcome, second.reload.outcome]
        end

        test "a call while the import is resolving does not load the rows of unresolved editions" do
          unresolved = goodreads_edition(title: "Broken")
          3.times { |n| @import.rows.create!(row_number: n + 1, goodreads_edition: unresolved, exclusive_shelf: "read") }
          @import.update!(status: :resolving)
          loaded = 0
          subscriber = ActiveSupport::Notifications.subscribe("instantiation.active_record") do |*, payload|
            loaded += payload[:record_count] if payload[:class_name] == "Books::GoodreadsImportRow"
          end

          save

          assert_equal 0, loaded
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
        end

        test "a date the member cleared on their own item is not filled again" do
          ::Services::UserLists::EnsureDefaults.call(user: @user, domain: :books, existing: [])
          item = list(:read).user_list_items.create!(listable: @book, completed_on: Date.new(2019, 1, 1))
          row(@book, exclusive_shelf: "read", date_read: Date.new(2024, 1, 1))
          save
          item.update!(completed_on: nil)
          row(@book, exclusive_shelf: "read", date_read: Date.new(2025, 1, 1))
          save

          assert_nil item.reload.completed_on
        end

        test "an item the member removed and added back undated is not dated by a later row" do
          row(@book, exclusive_shelf: "read", date_read: Date.new(2024, 1, 1))
          save
          only_item(list(:read), @book).destroy!
          list(:read).user_list_items.create!(listable: @book)
          row(@book, exclusive_shelf: "read", date_read: Date.new(2025, 1, 1))
          save

          assert_nil only_item(list(:read), @book).completed_on
        end

        test "a date the member set to what a later row also says is still the member's" do
          row(@book, exclusive_shelf: "read", date_read: Date.new(2021, 1, 1))
          save
          only_item(list(:read), @book).update!(completed_on: Date.new(2023, 1, 1))
          row(@book, exclusive_shelf: "read", date_read: Date.new(2023, 1, 1))
          save
          row(@book, exclusive_shelf: "read", date_read: Date.new(2024, 1, 1))
          save

          assert_equal Date.new(2023, 1, 1), only_item(list(:read), @book).completed_on
        end

        test "two books saved with different dates and then merged take the latest date of the rows" do
          row(@book, exclusive_shelf: "read", date_read: Date.new(2021, 1, 1))
          row(@other, exclusive_shelf: "read", date_read: Date.new(2023, 1, 1))
          save
          ::Books::Book::Merger.call(source: @other, target: @book)
          row(@book, exclusive_shelf: "read", date_read: Date.new(2024, 1, 1))
          save

          assert_equal Date.new(2024, 1, 1), list(:read).user_list_items.reload.sole.completed_on
        end

        # Sidekiq runs a job inside the query cache, and another session's
        # commit does not clear it: a repeated call must read afresh.
        test "a repeated call sees an edition settled meanwhile, with the query cache on" do
          edition = goodreads_edition(title: "Not yet")
          waiting = @import.rows.create!(row_number: 1, goodreads_edition: edition, exclusive_shelf: "to-read")
          @import.update!(status: :resolving)

          ActiveRecord::Base.cache do
            assert_equal 0, save.data[:books]
            ActiveRecord::Base.lease_connection.raw_connection.exec(
              "UPDATE books_goodreads_editions SET book_id = #{@book.id}, resolution = #{::Books::GoodreadsEdition.resolutions.fetch(:matched)} WHERE id = #{edition.id}"
            )
            assert_equal 1, save.data[:books]
          end

          assert waiting.reload.applied?
          assert_equal [@book.id], list(:want_to_read).user_list_items.reload.map(&:listable_id)
        end

        # The only ready book is moved to another book by a session of its own
        # right after the statement that chose the books: the query cache is on
        # and does not hear of that commit. The call takes the book it chose,
        # whose rows were read in the same statement, and leaves nothing pending.
        test "an edition moved to another book right after the books were chosen is still saved, with the query cache on" do
          moved_row = row(@other, exclusive_shelf: "to-read")
          moved = false
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
            next if moved || payload[:cached] || !payload[:sql].include?("MIN(")

            moved = true
            ActiveRecord::Base.lease_connection.raw_connection.exec("UPDATE books_goodreads_editions SET book_id = #{@book.id} WHERE book_id = #{@other.id}")
          end

          result = ActiveRecord::Base.cache { save }

          assert_equal 1, result.data[:books]
          assert moved_row.reload.applied?
          assert_empty @import.rows.pending
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
        end

        test "an edition moving to another book right after the save chose its books does not leave a row pending" do
          first = row(@book, exclusive_shelf: "to-read")
          second = row(@other, exclusive_shelf: "to-read")
          moved = false
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
            next if moved || !payload[:sql].include?("settled_book_id")

            moved = true
            ::Books::GoodreadsEdition.where(book_id: @other.id).update_all(book_id: @book.id)
          end

          result = save

          assert_equal 2, result.data[:books]
          assert_equal %w[applied applied], [first.reload.outcome, second.reload.outcome]
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
        end

        [nil, 1, 2].each do |limit|
          test "a loop of saves with limit #{limit.inspect} takes every ready book once and leaves no settled row pending, with the query cache on" do
            crime = books_books(:crime_and_punishment)
            [@book, @other, crime].each { |book| row(book, exclusive_shelf: "to-read") }
            taken = 0

            ActiveRecord::Base.cache do
              loop do
                count = WriteLibrary.call(import: @import, limit: limit).data[:books]
                break if count.zero?

                taken += count
              end
            end

            assert_equal 3, taken
            assert_empty @import.rows.pending
          end
        end

        test "a reading item the import wrote goes when a merge brings a read row to its book" do
          row(@book, exclusive_shelf: "currently-reading")
          row(@other, exclusive_shelf: "read")
          save
          ::Books::Book::Merger.call(source: @other, target: @book)
          row(@book, exclusive_shelf: "to-read")
          save

          assert_empty list(:reading).user_list_items.reload
        end

        test "a replaced review leaves no dead review id on the other saved rows of the book" do
          row(@book, number: 1, rating: 3, review_body: "A.", date_read: Date.new(2020, 1, 1))
          other_row = row(@other, number: 2, rating: 3, review_body: "B.", date_read: Date.new(2020, 1, 1))
          save
          ::Books::Book::Merger.call(source: @other, target: @book)
          row(@book, number: 3, rating: 5, review_body: "C.", date_read: Date.new(2022, 1, 1))
          save

          assert_equal "C.", ::Review.find_by!(user: @user, reviewable: @book).body
          assert_nil other_row.reload.applied["review_id"]
        end

        test "two shelf keys that lead to one list put the book on it once and leave no gap" do
          crime = books_books(:crime_and_punishment)
          row(@book, exclusive_shelf: "read", shelves: %w[classics])
          save
          custom("classics").update!(name: "Favorites")
          row(@other, exclusive_shelf: "read", shelves: %w[classics favorites])
          row(crime, exclusive_shelf: "read", shelves: %w[classics])
          save

          assert_equal [[@book.id, 1], [@other.id, 2], [crime.id, 3]], items(custom("Favorites")).sort_by(&:last)
        end

        test "a review replaced with HTML, a break and a quarter star is what one save writes" do
          body = "Second <b>bold</b><br/>line <i>two</i>"
          row(@book, rating: 3, review_body: "First.", date_read: Date.new(2020, 1, 1))
          save
          row(@book, rating: BigDecimal("3.75"), review_body: body, date_read: Date.new(2022, 1, 1))
          save

          alone = User.create!(email: "alone@example.com", role: :user, email_verified: false)
          once = ::Books::GoodreadsImport.create!(user: alone, status: :writing)
          once.rows.create!(row_number: 1, goodreads_edition: goodreads_edition(title: "Alone", book: @book, resolution: :matched, resolved_at: Time.current),
            exclusive_shelf: "read", rating: BigDecimal("3.75"), review_body: body, date_read: Date.new(2022, 1, 1))
          WriteLibrary.call(import: once)

          expected = ::Review.find_by!(user: alone, reviewable: @book)
          actual = ::Review.find_by!(user: @user, reviewable: @book)
          assert_equal [expected.rating, expected.body, expected.created_at], [actual.rating, actual.body, actual.created_at]
          assert_equal BigDecimal("3.75"), actual.rating
        end
      end
    end
  end
end
