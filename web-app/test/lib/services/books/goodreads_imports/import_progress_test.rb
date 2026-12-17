# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module GoodreadsImports
      class ImportProgressTest < ActiveSupport::TestCase
        include GoodreadsImportHelper

        setup do
          @user = User.create!(email: "progress@example.com", role: :user, email_verified: false)
          @import = ::Books::GoodreadsImport.create!(user: @user, status: :resolving, total_rows: 4)
        end

        def progress = ImportProgress.new(@import.reload)

        def row(number, book: nil, outcome: :pending, **edition)
          edition = goodreads_edition(title: "Progress #{number}", book: book, resolution: (:matched if book), **edition)
          @import.rows.create!(row_number: number, goodreads_edition: edition, outcome: outcome)
        end

        def numbers = [progress.done, progress.total, progress.percent]

        test "the total is known before a row is read, and rows with any answer count as done" do
          assert_equal [0, 4, 0], numbers

          row(1, book: books_books(:war_and_peace), outcome: :applied)
          row(2, outcome: :parked)
          row(3)
          assert_equal [2, 4, 50], numbers
        end

        test "100 percent means done" do
          @import.update!(total_rows: 484)
          ::Books::GoodreadsImportRow.insert_all!((1..484).map { |n| {import_id: @import.id, row_number: n, outcome: (n == 484) ? 0 : 3} })
          assert_equal [483, 484, 99], numbers

          @import.rows.pending.sole.update!(outcome: :unchecked)
          assert_equal [484, 484, 100], numbers
        end

        test "an older import with no rows yet is at zero" do
          @import.update!(total_rows: nil)

          assert_equal [0, 0, 0], numbers
        end

        test "the note says what is left only once nothing but Goodreads is" do
          row(1, book: books_books(:war_and_peace), outcome: :applied)
          row(2, book: books_books(:got), outcome: :skipped)
          row(3, verification: :pending)
          assert_equal ImportProgress::NOTE, progress.note

          @import.update!(status: :verifying)
          assert_equal "2 books are on your lists. 1 is still being checked with Goodreads, which can take a day or more when it's busy.",
            progress.note

          row(4).update!(retry_at: 1.hour.from_now)
          assert_equal ImportProgress::NOTE, progress.note
        end

        test "the note with nothing on the lists yet" do
          @import.update!(status: :verifying)
          [1, 2].each { |number| row(number, verification: :pending) }

          assert_equal "2 books are still being checked with Goodreads, which can take a day or more when it's busy.", progress.note
        end

        test "the newest books come first, once each, without the ones that were there already" do
          row(1, book: books_books(:war_and_peace), outcome: :applied).update_column(:updated_at, 3.minutes.ago)
          row(2, book: books_books(:got), outcome: :applied).update_column(:updated_at, 2.minutes.ago)
          row(3, book: books_books(:war_and_peace), outcome: :applied).update_column(:updated_at, 1.minute.ago)
          row(4, book: books_books(:crime_and_punishment), outcome: :skipped)

          assert_equal [books_books(:war_and_peace), books_books(:got)], progress.newest_books
          assert_equal [books_books(:war_and_peace)], progress.newest_books(1)
        end
      end
    end
  end
end
