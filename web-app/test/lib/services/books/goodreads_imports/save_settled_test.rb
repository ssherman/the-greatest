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

        test "a save whose books are all on the member's lists already, so skipped only, passes the guard" do
          settle_rows(@import, [1, 2])
          skip_them = ->(*) { @import.rows.pending.update_all(outcome: ::Books::GoodreadsImportRow.outcomes.fetch(:skipped)) }
          WriteLibrary.stubs(:call).with { |import:, limit:| skip_them.call }
            .returns(WriteLibrary::Result.new(success?: true, data: {books: 2}, errors: []),
              WriteLibrary::Result.new(success?: true, data: {books: 0}, errors: []))

          assert_equal 2, SaveSettled.call(import: @import).data[:books]
        end

        # An import of its own member with one settled book waiting to be saved,
        # on `edition` if one is given (so several imports wait on one id).
        def waiting_import(label, status: :verifying, edition: nil)
          build_library(user: library_user(label), spec: [{book: "War and Peace", exclusive_shelf: "read"}]).tap do |import|
            import.update!(status: status)
            settle_rows(import, [1])
            import.rows.update_all(goodreads_edition_id: edition.id) if edition
          end
        end

        def shared_edition
          @shared_import ||= waiting_import("shared")
          @shared_import.rows.first.goodreads_edition
        end

        def goodreads_id_of(import)
          import.rows.first.goodreads_edition.goodreads_book_id
        end

        def called_for(entry, *args)
          called = []
          SaveSettled.stubs(:call).with { |import:, **| called << import.id }.returns(nil)
          SaveSettled.public_send(entry, *args)
          called
        end

        test "for_goodreads_id calls each member import in progress with a pending row on a settled edition of that id, and no other" do
          edition = shared_edition
          wanted = [waiting_import("queued", status: :queued, edition: edition), waiting_import("resolving", status: :resolving, edition: edition),
            waiting_import("verifying", edition: edition), waiting_import("writing", status: :writing, edition: edition)]
          parked_edition = ::Books::GoodreadsEdition.create!(goodreads_book_id: edition.goodreads_book_id, title: "Parked", signature: "parked|x",
            primary_author: "x", resolution: :parked)
          wanted << waiting_import("parked", edition: parked_edition)
          waiting_import("parsing", status: :parsing, edition: edition)
          waiting_import("complete", status: :complete, edition: edition)
          waiting_import("rejected", edition: edition).update!(review_status: :rejected)
          waiting_import("replay", edition: edition).update_columns(source: ::Books::GoodreadsImport.sources.fetch(:legacy_replay))
          waiting_import("saved", edition: edition).rows.update_all(outcome: ::Books::GoodreadsImportRow.outcomes.fetch(:applied))
          unsettled_edition = ::Books::GoodreadsEdition.create!(goodreads_book_id: edition.goodreads_book_id, title: "Unsettled",
            signature: "unsettled|x", primary_author: "x")
          waiting_import("unsettled", edition: unsettled_edition)
          elsewhere = waiting_import("elsewhere")

          called = called_for(:for_goodreads_id, edition.goodreads_book_id)

          assert_equal (wanted.map(&:id) << @shared_import.id).sort, called.sort
          assert_not_includes called, elsewhere.id
        end

        test "for_verifying_imports calls only verifying member imports with a pending row on a settled edition" do
          wanted = waiting_import("verifying")
          waiting_import("resolving", status: :resolving)
          waiting_import("replay").update_columns(source: ::Books::GoodreadsImport.sources.fetch(:legacy_replay))
          waiting_import("rejected").update!(review_status: :rejected)
          waiting_import("saved").rows.update_all(outcome: ::Books::GoodreadsImportRow.outcomes.fetch(:applied))
          unsettled = ::Books::GoodreadsEdition.create!(goodreads_book_id: 99_000_002, title: "Unsettled", signature: "unsettled|y", primary_author: "x")
          waiting_import("unsettled", edition: unsettled)

          assert_equal [wanted.id], called_for(:for_verifying_imports)
        end

        test "an error that another try can cure re-raises from both entry points, before the next import" do
          waiting_import("one")
          waiting_import("two")
          [ActiveRecord::Deadlocked, ActiveRecord::SerializationFailure, ActiveRecord::LockWaitTimeout,
            ActiveRecord::QueryAborted, ActiveRecord::StatementTimeout, ActiveRecord::ConnectionNotEstablished].each do |error|
            SaveSettled.stubs(:call).raises(error, "again")

            assert_raises(error) { SaveSettled.for_verifying_imports }
            assert_raises(error) { SaveSettled.for_goodreads_id(goodreads_id_of(::Books::GoodreadsImport.verifying.first)) }
          end
        end

        test "a Postgres error from one import's own data is logged with its id and the other imports are still saved" do
          edition = shared_edition
          bad = waiting_import("bad", edition: edition)
          good = waiting_import("good", edition: edition)
          ::Books::GoodreadsImportRow.where(import_id: bad.id).update_all(date_added: Date.new(300_000, 1, 1))
          Rails.logger.expects(:error).with(regexp_matches(/import #{bad.id} failed: ActiveRecord::StatementInvalid/)).at_least_once

          SaveSettled.for_goodreads_id(goodreads_id_of(bad))
          SaveSettled.for_verifying_imports

          assert_equal [1, 0], [good.rows.applied.count, bad.rows.applied.count]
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
