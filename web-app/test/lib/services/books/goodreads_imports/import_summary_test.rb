# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module GoodreadsImports
      class ImportSummaryTest < ActiveSupport::TestCase
        include GoodreadsImportHelper

        # One import saved by the real WriteLibrary:
        #  1-2 two editions of War and Peace, the first rated
        #  3   A Game of Thrones, with a review and no rating, on sci-fi
        #  4   Crime and Punishment, on the read list already
        #  5   Cannery Row, currently reading, on sci-fi and on classics
        #  6-8 given up on, 9 unfinished
        setup do
          ::Books::ReadingGoals::PurgeCachedPagesJob.stubs(:perform_async)
          @user = User.create!(email: "summary@example.com", role: :user, email_verified: false)
          ::Books::UserList.find_by!(user: @user, list_type: :read).user_list_items.create!(listable: book("Crime and Punishment"))
          @classics = ::Books::UserList.create!(user: @user, list_type: :custom, name: "Classics")
          @import = ::Books::GoodreadsImport.create!(user: @user, status: :resolving, total_rows: 9)
          row(1, "War and Peace", exclusive_shelf: "read", rating: 5)
          row(2, "War and Peace", exclusive_shelf: "read")
          row(3, "A Game of Thrones", exclusive_shelf: "to-read", shelves: %w[to-read sci-fi], rating: 0, review_body: "Long.")
          row(4, "Crime and Punishment", exclusive_shelf: "read")
          row(5, "Cannery Row", exclusive_shelf: "currently-reading", shelves: ["sci-fi", "classics"])
          WriteLibrary.call(import: @import)
          given_up(6, :parked, "Title" => "Nowhere", "Author" => "No One")
          given_up(7, :unchecked, "Title" => "Silent", "Author" => "")
          given_up(8, :failed, "Title" => "", "Author" => nil)
          @import.rows.create!(row_number: 9, raw: {"Title" => "Unfinished"})
        end

        def book(title)
          ::Books::Book.find_by!(title: title)
        end

        def row(number, title, **attributes)
          edition = goodreads_edition(title: "#{title} #{number}", book: book(title), resolution: :matched, resolved_at: Time.current)
          @import.rows.create!({row_number: number, goodreads_edition: edition}.merge(attributes))
        end

        def given_up(number, outcome, raw)
          @import.rows.create!(row_number: number, outcome: outcome, raw: raw)
        end

        def summary = ImportSummary.new(@import.reload)

        def lists
          summary.lists.map { |count| [count.list.name, count.books, count.added, count.new] }
        end

        test "a book counts once, and one that was there before is counted too" do
          assert_equal [4, 1, 1, 1], [summary.books_count, summary.ratings_count, summary.reviews_count, summary.already_count]
        end

        test "each list has the file's books on it, what was added, and whether the import made it" do
          assert_equal [["Books I've Read", 2, 1, false], ["sci fi", 2, 2, true], ["Books I Want to Read", 1, 1, false],
            ["Books I'm Reading", 1, 1, false], ["Classics", 1, 1, false]].sort, lists.sort
          assert_equal [2, 2, 1, 1, 1], summary.lists.map(&:books)
          assert_equal 5, summary.lists_count
        end

        test "with nothing there before, a book removed later does not make the rest look new" do
          first = @user.goodreads_imports.create!(status: :complete)
          list = ::Books::UserList.find_by!(user: @user, list_type: :want_to_read)
          edition = goodreads_edition(title: "Removed", book: book("A Clash of Kings"), resolution: :matched, resolved_at: Time.current)
          first.rows.create!(row_number: 1, goodreads_edition: edition, outcome: :applied, exclusive_shelf: "to-read", applied: {"list_item_ids" => [0]})

          assert_equal [[list, 1, 1]], ImportSummary.new(first).lists.map { |count| [count.list, count.books, count.added] }
        end

        test "a read book is not counted as being read" do
          row(10, "Cannery Row", exclusive_shelf: "read")
          WriteLibrary.call(import: @import)

          assert_equal [["Books I've Read", 3]], lists.filter_map { |name, books| [name, books] if name.start_with?("Books I've", "Books I'm") }
        end

        test "a renamed list goes by its new name; a deleted one is no longer shown, and the totals stay" do
          @classics.update!(name: "Old favourites")
          ::Books::UserList.find_by!(user: @user, name: "sci fi").destroy!

          assert_includes lists, ["Old favourites", 1, 1, false]
          assert_not_includes lists.map(&:first), "sci fi"
          assert_equal [4, 5], [summary.books_count, summary.lists_count]
        end

        test "a book on two shelves that lead to one list counts once on it" do
          sci_fi = ::Books::UserList.find_by!(user: @user, name: "sci fi")
          @import.update!(shelf_lists: {"sci fi" => {"id" => sci_fi.id, "created" => true}, "classics" => {"id" => sci_fi.id, "created" => false}})

          assert_includes lists, ["sci fi", 2, 2, true]
        end

        test "an import from before lists and totals were recorded has the same summary, without new marks" do
          before = [summary.books_count, summary.already_count, lists.map { |name, books, added, _| [name, books, added] }.sort]
          @import.update!(shelf_lists: {}, total_rows: nil)

          assert_equal before, [summary.books_count, summary.already_count, lists.map { |name, books, added, _| [name, books, added] }.sort]
          assert_equal [false], lists.map(&:last).uniq
        end

        test "books come once each, in the file's order" do
          row(10, "Crime and Punishment", exclusive_shelf: "read")
          WriteLibrary.call(import: @import)

          assert_equal ["War and Peace", "A Game of Thrones", "Crime and Punishment", "Cannery Row"], summary.books.map(&:title)
          assert_equal 4, summary.books.count
        end

        test "what could not be added says why, in the file's order" do
          assert_equal [["Nowhere", "No One", "Goodreads has no matching page for this book"],
            ["Silent", nil, "We couldn't check this book with Goodreads"],
            ["Row 8", nil, "This row in the file was blank or damaged"]],
            summary.missing.map { |missing| [missing.title, missing.author, missing.reason] }
          assert_equal [3, 1], [summary.missing_count, summary.missing(1).size]
        end

        test "an older import's failed match was not a damaged row" do
          @import.rows.create!(row_number: 11, outcome: :failed, raw: {"Title" => "Old failure"}, goodreads_edition: goodreads_edition(title: "Old failure"))

          assert_equal "We couldn't check this book with Goodreads", summary.missing.last.reason
        end

        test "a row that only lacks its Goodreads id says so; a blank one is still damaged" do
          {11 => {"Title" => "Emma", "Author" => "Jane Austen"}, 12 => {}}.each do |number, fields|
            parsed = ::Books::Goodreads::ExportRow.new(row_number: number, fields: fields)
            @import.rows.create!(row_number: number, outcome: :failed, raw: fields, error: parsed.errors.join("; "))
          end

          assert_equal ["This row has no Goodreads Book Id", "This row in the file was blank or damaged"],
            summary.missing.last(2).map(&:reason)
        end

        test "an import with no rows has nothing to show" do
          empty = ImportSummary.new(@user.goodreads_imports.create!(status: :complete))

          assert_equal [0, 0, 0, 0, 0, 0, [], [], []], [empty.books_count, empty.ratings_count, empty.reviews_count, empty.already_count,
            empty.lists_count, empty.missing_count, empty.lists, empty.missing, empty.books.to_a]
        end
      end
    end
  end
end
