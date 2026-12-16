# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module GoodreadsImports
      class SaveSettledTest < ActiveSupport::TestCase
        include GoodreadsLibraryHelper

        setup do
          ::Books::ReadingGoals::PurgeCachedPagesJob.stubs(:perform_async)
          @user = library_user("saver")
          titles = ["War and Peace", "Crime and Punishment", "A Game of Thrones", "A Clash of Kings", "Of Mice and Men"]
          @import = build_library(user: @user, spec: titles.map { |title| {book: title, exclusive_shelf: "read"} })
          @import.update!(status: :resolving)
        end

        def with_save_books(count)
          config = Rails.application.config.x.goodreads_imports
          was = config.save_books
          config.save_books = count
          yield
        ensure
          config.save_books = was
        end

        def read_items
          ::Books::UserList.find_by!(user: @user, list_type: :read).user_list_items.count
        end

        test "saves every settled book, a batch at a time, and says how many" do
          settle_rows(@import, [1, 2, 3, 4, 5])

          result = with_save_books(2) { SaveSettled.call(import: @import) }

          assert_equal [true, 5, 5], [result.success?, result.data[:books], read_items]
          assert_equal 5, @import.rows.applied.count
        end

        test "asks for the configured number of books at a time, until a call takes none" do
          settle_rows(@import, [1, 2, 3])
          sizes = []
          # Each fake call settles as many pending rows as it reports.
          settle = ->(count) { @import.rows.pending.limit(count).update_all(outcome: ::Books::GoodreadsImportRow.outcomes.fetch(:applied)) }
          reports = [2, 1, 0]
          WriteLibrary.stubs(:call).with { |import:, limit:| sizes << limit && settle.call(reports[sizes.size - 1]) }.returns(
            WriteLibrary::Result.new(success?: true, data: {books: 2}, errors: []),
            WriteLibrary::Result.new(success?: true, data: {books: 1}, errors: []),
            WriteLibrary::Result.new(success?: true, data: {books: 0}, errors: [])
          )

          result = with_save_books(2) { SaveSettled.call(import: @import) }

          assert_equal [[2, 2, 2], 3], [sizes, result.data[:books]]
        end

        test "nothing settled saves nothing and does not touch the import" do
          freeze_time
          @import.update_columns(updated_at: 1.hour.ago)

          result = SaveSettled.call(import: @import, heartbeat: true)

          assert_equal [0, 0], [result.data[:books], read_items]
          assert_equal 1.hour.ago, @import.reload.updated_at
        end

        test "the run's own save touches the import after each batch that took books" do
          settle_rows(@import, [1, 2, 3])
          freeze_time
          @import.update_columns(updated_at: 1.hour.ago)
          touches = 0
          ::Books::GoodreadsImport.any_instance.stubs(:touch).with { touches += 1 }.returns(true)

          with_save_books(2) { SaveSettled.call(import: @import, heartbeat: true) }

          assert_equal 2, touches
        end

        test "by default a save leaves the import's updated_at alone, so a settle job cannot hide a dead run" do
          settle_rows(@import, [1, 2, 3])
          freeze_time
          @import.update_columns(updated_at: 1.hour.ago)

          SaveSettled.call(import: @import)

          assert_equal 3, read_items
          assert_equal 1.hour.ago, @import.reload.updated_at
        end

        test "an import that is not in progress is left alone" do
          settle_rows(@import, [1, 2])
          @import.update!(status: :complete)

          assert_equal [0, 0], [SaveSettled.call(import: @import).data[:books], read_items]
        end

        test "a save that reports books but writes none is raised at once, before the import is touched" do
          freeze_time
          @import.update_columns(updated_at: 1.hour.ago)
          WriteLibrary.stubs(:call).returns(WriteLibrary::Result.new(success?: true, data: {books: 1}, errors: []))
          WriteLibrary.expects(:call).once.returns(WriteLibrary::Result.new(success?: true, data: {books: 1}, errors: []))

          assert_raises(RuntimeError) { SaveSettled.call(import: @import, heartbeat: true) }
          assert_equal 1.hour.ago, @import.reload.updated_at
        end

        test "a save that never runs out of books is a fault, not an endless loop" do
          WriteLibrary.stubs(:call).returns(WriteLibrary::Result.new(success?: true, data: {books: 1}, errors: []))

          error = assert_raises(RuntimeError) { SaveSettled.call(import: @import) }
          assert_match(/saved no more rows than before/, error.message)
        end

        test "rows that become pending while a save runs raise nothing" do
          settle_rows(@import, [1, 2])
          edition = @import.rows.first.goodreads_edition
          calls = 0
          # A rerun or a parse adds pending rows during the save, so the pending count rises with the saved one.
          WriteLibrary.stubs(:call).with do |import:, limit:|
            calls += 1
            if calls == 1
              @import.rows.pending.first.update_columns(outcome: ::Books::GoodreadsImportRow.outcomes.fetch(:applied))
              2.times { |n| @import.rows.create!(row_number: 200 + n, goodreads_edition: edition) }
            end
            true
          end.returns(WriteLibrary::Result.new(success?: true, data: {books: 1}, errors: []),
            WriteLibrary::Result.new(success?: true, data: {books: 0}, errors: []))

          assert_equal 1, SaveSettled.call(import: @import).data[:books]
        end

        test "for_goodreads_id leaves an import still parsing alone" do
          settle_rows(@import, [1])
          @import.update!(status: :parsing)

          SaveSettled.for_goodreads_id(@import.rows.first.goodreads_edition.goodreads_book_id)

          assert_equal 0, read_items
        end

        test "an error while saving is raised, and what an earlier batch saved stays saved" do
          settle_rows(@import, [1, 2, 3])
          WriteReviews.stubs(:call).returns([]).then.raises(RuntimeError, "boom")

          assert_raises(RuntimeError) { with_save_books(2) { SaveSettled.call(import: @import) } }
          assert_equal 2, read_items
        end
      end
    end
  end
end
