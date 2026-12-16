# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module GoodreadsImports
      class ResolveImportTest < ActiveSupport::TestCase
        include GoodreadsImportHelper
        include GoodreadsLibraryHelper

        # Not 656: the war_and_peace_edition fixture holds 656 under this
        # signature, already resolved, and would be reused without a finder run.
        WAR_AND_PEACE = {"Book Id" => "12345678", "Title" => "War and Peace", "Author" => "Leo Tolstoy",
                         "Original Publication Year" => "1869"}.freeze
        QUIET_YEAR = {"Book Id" => "90000001", "Title" => "The Quiet Year", "Author" => "Anna Brenner"}.freeze

        setup do
          stub_resolution_services
          # These tests are about resolving: a book they settle must stay a
          # pending row. The tests at the end ("the run saves as it goes")
          # call #saving to let the real save happen.
          SaveSettled.stubs(:call)
          @import = ::Books::GoodreadsImport.create!(user: users(:editor_user), status: :resolving)
          # QUIET_YEAR's page is cached, so its book is created at once.
          goodreads_page(goodreads_book_id: 90_000_001)
        end

        def parse(*rows)
          ParseRows.call(import: @import, rows: goodreads_rows(*rows))
        end

        def counters
          @import.reload.slice(:matched_count, :created_count, :flagged_count, :parked_count, :ai_calls_count).values
        end

        test "resolves each edition once and sets the counters" do
          parse(WAR_AND_PEACE, WAR_AND_PEACE, QUIET_YEAR, {"Title" => "No Id", "Author" => "Anna Brenner"})

          ResolveImport.call(import: @import)

          assert_equal [1, 1, 0, 0, 0], counters
          assert_equal 2, ::MatchDecision.where(subject_type: "Books::GoodreadsEdition", subject_id: @import.editions.select(:id)).count
        end

        test "an edition left waiting for Goodreads is asked for through its import's turns" do
          ::Books::GoodreadsPage.delete_all
          parse(WAR_AND_PEACE, QUIET_YEAR)
          ::Books::Goodreads::FetchPageJob.expects(:request).with([90_000_001])

          ResolveImport.call(import: @import)

          assert_not_nil @import.editions.find_by(goodreads_book_id: 90_000_001).lookup_requested_at
        end

        test "after each edition that waits or is parked, the stop rule runs before the next lookups are asked for" do
          parse(WAR_AND_PEACE, QUIET_YEAR, {"Book Id" => "90000002", "Title" => "A", "Author" => "B"},
            {"Book Id" => "90000003", "Title" => "C", "Author" => "D"})
          outcomes = %i[matched pending parked cached].map { |outcome| ResolveEdition::Result.new(success?: true, data: {outcome: outcome}, errors: []) }
          ResolveEdition.stubs(:call).returns(*outcomes)
          order = sequence("turns")
          StopLookups.expects(:call).with(import: @import).in_sequence(order).returns(StopLookups::Result.new(success?: true, data: {stopped: false}, errors: []))
          RequestLookups.expects(:call).with(import: @import).in_sequence(order)
          StopLookups.expects(:call).with(import: @import).in_sequence(order).returns(StopLookups::Result.new(success?: true, data: {stopped: false}, errors: []))

          ResolveImport.call(import: @import)
        end

        test "once the import has stopped, an edition no pending row waits on is not resolved" do
          parse(QUIET_YEAR, {"Book Id" => "90000002", "Title" => "A", "Author" => "B"})
          first, second = @import.rows.order(:row_number).to_a
          ResolveEdition.expects(:call).once.with do |edition:, **|
            second.update!(outcome: :unchecked)
            edition.id == first.goodreads_edition_id
          end.returns(ResolveEdition::Result.new(success?: true, data: {outcome: :pending}, errors: []))
          StopLookups.stubs(:call).returns(StopLookups::Result.new(success?: true, data: {stopped: true}, errors: []))
          RequestLookups.stubs(:call)

          ResolveImport.call(import: @import)
        end

        test "each edition resolved touches the import, the recovery sweep's heartbeat" do
          parse(WAR_AND_PEACE, QUIET_YEAR)
          ::Books::GoodreadsImport.any_instance.expects(:touch).twice

          ResolveImport.call(import: @import)
        end

        test "an edition that fails still touches the import" do
          parse(WAR_AND_PEACE)
          ResolveEdition.stubs(:call).raises(ArgumentError, "boom")
          ::Books::GoodreadsImport.any_instance.expects(:touch).once

          ResolveImport.call(import: @import)
        end

        test "an import rejected mid-run resolves no further editions" do
          parse(WAR_AND_PEACE, QUIET_YEAR)
          import_id = @import.id
          ResolveEdition.expects(:call).once.with do |**|
            ::Books::GoodreadsImport.where(id: import_id).update_all(review_status: ::Books::GoodreadsImport.review_statuses[:rejected])
          end.returns(ResolveEdition::Result.new(success?: true, data: {outcome: :matched}, errors: []))

          ResolveImport.call(import: @import)
        end

        test "a row set aside is not resolved again, so its edition is not asked for a second time" do
          ::Books::GoodreadsPage.delete_all
          parse(QUIET_YEAR)
          edition = @import.editions.sole
          edition.update!(verification: :pending, pending_import: @import)
          SetAside.call(rows: @import.rows, detail: "could not be checked with Goodreads")
          ::DataImporters::Books::Book::Finder.any_instance.expects(:call).never

          ResolveImport.call(import: @import)

          assert_equal [true, nil], [edition.reload.verification_not_needed?, edition.resolved_at]
        end

        test "a flagged decision is counted" do
          ::Search::Books::Search::BookByTitleAndAuthors.stubs(:call).returns([search_hit(books_books(:war_and_peace))])
          stub_matching_ai(selected_index: 1, confidence: "medium")
          parse(WAR_AND_PEACE.merge("Title" => "War and Peace in the Garden"))

          ResolveImport.call(import: @import)

          assert_equal [1, 0, 1, 0, 1], counters
        end

        test "a failing edition records its error on its rows, the rest resolve, and a retry clears it" do
          parse(WAR_AND_PEACE, QUIET_YEAR)
          real = ::DataImporters::Books::Book::Finder.new
          flaky = Object.new
          flaky.define_singleton_method(:call) do |query:, **options|
            raise "AI timeout" if query.title == "The Quiet Year"

            real.call(query: query, **options)
          end

          ResolveImport.call(import: @import, finder: flaky)

          quiet = @import.rows.joins(:goodreads_edition).find_by!(books_goodreads_editions: {title: "The Quiet Year"})
          assert_equal "resolution failed: RuntimeError: AI timeout", quiet.error
          assert_equal [1, 0], counters.first(2)

          # The row waits for its retry time, so the retry comes after it.
          travel 11.minutes
          ResolveImport.call(import: @import)

          assert_nil quiet.reload.error
          assert_equal [1, 1], counters.first(2)
        end

        # A finder that raises for the named titles, as an AI service that is down.
        def down_finder(*titles)
          real = ::DataImporters::Books::Book::Finder.new
          counter = Hash.new(0)
          finder = Object.new
          finder.define_singleton_method(:calls) { counter }
          finder.define_singleton_method(:call) do |query:, **options|
            counter[query.title] += 1
            raise "AI timeout" if titles.include?(query.title)

            real.call(query: query, **options)
          end
          finder
        end

        def quiet_row
          @import.rows.joins(:goodreads_edition).find_by!(books_goodreads_editions: {title: "The Quiet Year"})
        end

        test "a failed match counts, keeps the error and sets the retry time from the first delay" do
          freeze_time
          parse(QUIET_YEAR)

          ResolveImport.call(import: @import, finder: down_finder("The Quiet Year"))

          row = quiet_row
          assert_equal [1, 10.minutes.from_now, "resolution failed: RuntimeError: AI timeout", "pending"],
            [row.match_failures, row.retry_at, row.error, row.outcome]
        end

        test "each failed match waits longer: 10 minutes, 2 hours, 22 hours" do
          freeze_time
          parse(QUIET_YEAR)
          finder = down_finder("The Quiet Year")
          waits = []

          3.times do
            ResolveImport.call(import: @import, finder: finder)
            waits << (quiet_row.retry_at - Time.current).to_i
            travel_to quiet_row.retry_at
          end

          assert_equal [10.minutes, 2.hours, 22.hours].map(&:to_i), waits
          assert_equal 3, finder.calls["The Quiet Year"]
        end

        test "the fourth failed match sets the row aside as could not be matched, keeping the error" do
          freeze_time
          parse(QUIET_YEAR)
          finder = down_finder("The Quiet Year")

          3.times do
            ResolveImport.call(import: @import, finder: finder)
            travel_to quiet_row.retry_at
          end
          assert_equal "pending", quiet_row.outcome
          ResolveImport.call(import: @import, finder: finder)

          row = quiet_row
          assert_equal ["unchecked", "could not be matched", "resolution failed: RuntimeError: AI timeout", 4, nil],
            [row.outcome, row.outcome_detail, row.error, row.match_failures, row.retry_at]
          assert_equal 4, finder.calls["The Quiet Year"]
        end

        test "a row waiting for its retry is not tried again before its time, and is once it is due" do
          freeze_time
          parse(QUIET_YEAR)
          finder = down_finder("The Quiet Year")
          ResolveImport.call(import: @import, finder: finder)

          travel 9.minutes
          ResolveImport.call(import: @import, finder: finder)
          assert_equal 1, finder.calls["The Quiet Year"]

          travel 1.minute
          ResolveImport.call(import: @import, finder: finder)
          assert_equal 2, finder.calls["The Quiet Year"]
        end

        test "a match that works clears the error, the retry time and nothing else on the row" do
          freeze_time
          parse(QUIET_YEAR)
          ResolveImport.call(import: @import, finder: down_finder("The Quiet Year"))
          travel 11.minutes

          ResolveImport.call(import: @import)

          row = quiet_row
          assert_equal [nil, nil, 1, "pending"], [row.error, row.retry_at, row.match_failures, row.outcome]
        end

        test "a failed match counts only this import's rows, and only the pending ones" do
          freeze_time
          parse(QUIET_YEAR)
          mine = quiet_row
          other = ::Books::GoodreadsImport.create!(user: users(:regular_user), status: :verifying)
          bystander = other.rows.create!(row_number: 1, goodreads_edition: mine.goodreads_edition)
          aside = @import.rows.create!(row_number: 2, goodreads_edition: mine.goodreads_edition, outcome: :unchecked)

          ResolveImport.call(import: @import, finder: down_finder("The Quiet Year"))

          assert_equal [0, nil, 0], [bystander.reload.match_failures, bystander.retry_at, aside.reload.match_failures]
          assert_equal 1, mine.reload.match_failures
        end

        test "a settled edition and one waiting for Goodreads are not resolved again" do
          parse(WAR_AND_PEACE, QUIET_YEAR)
          ResolveImport.call(import: @import)
          waiting = @import.rows.joins(:goodreads_edition).where(books_goodreads_editions: {title: "War and Peace"}).sole.goodreads_edition
          waiting.update!(resolution: nil, resolved_at: nil, book: nil, verification: :pending)
          ResolveEdition.expects(:call).never

          ResolveImport.call(import: @import)
        end

        test "a book that is gone is resolved again whatever its row's retry time" do
          parse(QUIET_YEAR)
          ResolveImport.call(import: @import)
          @import.editions.sole.book.destroy!

          ResolveImport.call(import: @import)

          assert @import.editions.sole.reload.book_id.present?
        end

        test "an edition no pending row of this import names is skipped, whether or not the import has stopped" do
          parse(QUIET_YEAR, {"Book Id" => "90000002", "Title" => "A", "Author" => "B"})
          first, second = @import.rows.order(:row_number).to_a
          ResolveEdition.expects(:call).once.with do |edition:, **|
            second.update!(outcome: :unchecked)
            edition.id == first.goodreads_edition_id
          end.returns(ResolveEdition::Result.new(success?: true, data: {outcome: :pending}, errors: []))
          StopLookups.stubs(:call).returns(StopLookups::Result.new(success?: true, data: {stopped: false}, errors: []))
          RequestLookups.stubs(:call)

          ResolveImport.call(import: @import)
        end

        test "an error asking Goodreads to stop or to look up neither fails the import nor the edition" do
          ::Books::GoodreadsPage.delete_all
          parse(QUIET_YEAR)
          StopLookups.stubs(:call).raises(RuntimeError, "stop broke")
          RequestLookups.stubs(:call).raises(RuntimeError, "request broke")

          result = ResolveImport.call(import: @import)

          edition = @import.editions.sole
          assert result.success?
          assert_equal [true, nil, 0], [edition.verification_pending?, quiet_row.error, quiet_row.match_failures]
        end

        test "a Postgres error from asking for lookups still stops the import" do
          ::Books::GoodreadsPage.delete_all
          parse(QUIET_YEAR)
          StopLookups.stubs(:call).raises(ActiveRecord::StatementInvalid, "connection lost")

          assert_raises(ActiveRecord::StatementInvalid) { ResolveImport.call(import: @import) }
        end

        test "a book that is gone and whose match then fails is tried again, not left for the writer" do
          freeze_time
          parse(QUIET_YEAR)
          ResolveImport.call(import: @import)
          @import.editions.sole.book.destroy!

          ResolveImport.call(import: @import, finder: down_finder("The Quiet Year"))

          assert_equal [1, 10.minutes.from_now], [quiet_row.match_failures, quiet_row.retry_at]
          assert_equal [quiet_row], @import.rows.awaiting_match.to_a
        end

        test "a created book later merged into another counts as matched, not created" do
          parse(QUIET_YEAR)
          ResolveImport.call(import: @import)
          ::Books::Book::Merger.call(source: @import.editions.sole.book, target: books_books(:war_and_peace))

          ResolveImport.call(import: @import)

          assert_equal [1, 0], counters.first(2)
        end

        test "a created book deleted and created again counts once" do
          parse(QUIET_YEAR)
          ResolveImport.call(import: @import)
          @import.editions.sole.book.destroy!

          ResolveImport.call(import: @import)

          assert_equal [0, 1], counters.first(2)
        end

        test "a Postgres error stops the import" do
          parse(QUIET_YEAR)
          broken = Object.new
          broken.define_singleton_method(:call) { |**| raise ActiveRecord::StatementInvalid, "connection lost" }

          assert_raises(ActiveRecord::StatementInvalid) { ResolveImport.call(import: @import, finder: broken) }
        end

        test "running it again asks the finder nothing and leaves the counters alone" do
          parse(WAR_AND_PEACE, QUIET_YEAR)
          ResolveImport.call(import: @import)
          before = counters
          finder = mock("finder")
          finder.expects(:call).never

          assert_no_difference(["::Books::Book.count", "::MatchDecision.count"]) { ResolveImport.call(import: @import, finder: finder) }

          assert_equal before, counters
        end

        test "an edition waiting on Goodreads is neither matched nor created yet" do
          parse({"Book Id" => "90000002", "Title" => "The Loud Year", "Author" => "Anna Brenner"})

          result = ResolveImport.call(import: @import)

          assert_equal 1, result.data[:outcomes][:pending]
          assert_equal [0, 0, 0, 0, 0], counters
        end

        # --- the run saves as it goes ---

        def saving
          SaveSettled.unstub(:call)
        end

        def with_goodreads_config(**settings)
          config = Rails.application.config.x.goodreads_imports
          was = settings.keys.index_with { |key| config[key] }
          settings.each { |key, value| config[key] = value }
          yield
        ensure
          was.each { |key, value| config[key] = value }
        end

        def read_list
          ::Books::UserList.find_by!(user: @import.user, list_type: :read)
        end

        # `count` unresolved editions whose pages are cached, so each is
        # created at once, on the read shelf.
        def parse_slow_books(count)
          rows = Array.new(count) do |index|
            id = 92_000_000 + index
            title = "Saved As It Goes #{index}"
            goodreads_page(goodreads_book_id: id, title: title)
            {"Book Id" => id.to_s, "Title" => title, "Author" => "Anna Brenner", "Exclusive Shelf" => "read"}
          end
          parse(*rows)
        end

        # A finder that notes how many items the read list holds when it is
        # asked, and runs `before` first.
        def watching_finder(seen, user: @import.user, &before)
          real = ::DataImporters::Books::Book::Finder.new
          list = -> { ::Books::UserList.where(user: user, list_type: :read).first&.user_list_items&.count.to_i }
          finder = Object.new
          finder.define_singleton_method(:call) do |query:, **options|
            seen << list.call
            before&.call
            real.call(query: query, **options)
          end
          finder
        end

        test "books matched before the run are on the lists before the first edition is resolved, in three saves" do
          saving
          user = library_user("returning")
          import = build_library(user: user, spec: Array.new(250) { |index| {book: "Matched Book #{index}", exclusive_shelf: "read"} })
          settle_rows(import, (1..250).to_a)
          import.update!(status: :resolving)
          goodreads_edition(title: "The Quiet Year", goodreads_book_id: 90_000_001)
          import.rows.create!(row_number: 251, goodreads_edition: ::Books::GoodreadsEdition.find_by!(goodreads_book_id: 90_000_001),
            exclusive_shelf: "read")
          locks = 0
          counter = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
            locks += 1 if payload[:sql].include?("FOR NO KEY UPDATE") && payload[:sql].include?("books_goodreads_imports")
          end
          seen = []
          saves_before = nil
          finder = watching_finder(seen, user: user) { saves_before = locks }

          with_goodreads_config(save_after_editions: 1000) { ResolveImport.call(import: import, finder: finder) }

          assert_equal [250], seen
          # Three saves that took books, and the one that found none.
          assert_equal 4, saves_before
          assert_equal 251, ::Books::UserList.find_by!(user: user, list_type: :read).user_list_items.count
        ensure
          ActiveSupport::Notifications.unsubscribe(counter) if counter
        end

        test "26 editions with the clock stopped: 25 are saved when the 26th starts" do
          saving
          freeze_time
          parse_slow_books(26)
          seen = []

          ResolveImport.call(import: @import, finder: watching_finder(seen))

          assert_equal [0] * 25 + [25], seen
          assert_equal 26, read_list.user_list_items.count
        end

        test "an edition that took 11 seconds is saved before the next one starts" do
          saving
          parse_slow_books(2)
          seen = []

          ResolveImport.call(import: @import, finder: watching_finder(seen) { travel 11.seconds })

          assert_equal [0, 1], seen
        end

        test "the timer runs from the last save, not from the start of the run" do
          saving
          parse_slow_books(3)
          seen = []
          # 6 seconds an edition: the save after the second (12 s), not before.
          ResolveImport.call(import: @import, finder: watching_finder(seen) { travel 6.seconds })

          assert_equal [0, 0, 2], seen
        end

        test "a slice that ends with editions left leaves every settled book saved" do
          saving
          parse_slow_books(3)

          result = with_goodreads_config(save_after_editions: 1000, save_after: 1.hour.to_i) do
            ResolveImport.call(import: @import, deadline: 1.second.ago)
          end

          assert_equal 1, @import.rows.joins(:goodreads_edition).where.not(books_goodreads_editions: {book_id: nil}).count
          assert_equal [false, 1], [result.data[:finished], read_list.user_list_items.count]
        end

        test "an import rejected mid-run writes nothing more" do
          saving
          parse_slow_books(2)
          import_id = @import.id
          reject = -> { ::Books::GoodreadsImport.where(id: import_id).update_all(review_status: ::Books::GoodreadsImport.review_statuses[:rejected]) }

          ResolveImport.call(import: @import, finder: watching_finder([], &reject))

          assert_equal 0, ::Books::UserList.where(user: @import.user, list_type: :read).first&.user_list_items&.count.to_i
        end

        test "counters are right after the final save" do
          saving
          parse_slow_books(2)

          ResolveImport.call(import: @import)

          assert_equal [0, 2], counters.first(2)
          assert_equal 2, read_list.user_list_items.count
        end

        test "an error while saving is the run's: it leaves ResolveImport and no edition is counted as failed" do
          saving
          parse_slow_books(2)
          WriteLibrary.stubs(:call).raises(RuntimeError, "save broke")

          assert_raises(RuntimeError) { ResolveImport.call(import: @import) }
          assert_equal [0, 0], [@import.rows.where.not(error: nil).count, @import.rows.sum(:match_failures)]
        end

        test "a dry run saves nothing: no list, item or review is written, though its book matches" do
          saving
          bytes = goodreads_csv(WAR_AND_PEACE.merge("Exclusive Shelf" => "read", "My Rating" => "4", "My Review" => "Fine"))
          writes = []
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
            writes << payload[:sql] if payload[:sql].match?(/\AINSERT INTO "(user_list_items|user_lists|reviews)"/)
          end

          report = DryRun.call(bytes: bytes, user: users(:regular_user)).data[:report]

          assert_match "matched", report
          assert_empty writes
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
        end

        test "the run's saves pass heartbeat, so a long save is a run at work" do
          saving
          parse_slow_books(1)
          SaveSettled.expects(:call).with(import: @import, heartbeat: true).at_least_once
            .returns(SaveSettled::Result.new(success?: true, data: {books: 0}, errors: []))

          ResolveImport.call(import: @import)
        end

        test "a save that fails after editions were created leaves the counters right, and the save's own error" do
          saving
          parse_slow_books(3)
          WriteLibrary.stubs(:call).returns(WriteLibrary::Result.new(success?: true, data: {books: 0}, errors: []))
            .then.raises(RuntimeError, "save broke")

          error = with_goodreads_config(save_after_editions: 2) do
            assert_raises(RuntimeError) { ResolveImport.call(import: @import) }
          end

          assert_equal "save broke", error.message
          assert_equal 2, @import.reload.created_count
        end

        test "an error in the count after a failed save does not replace the save's" do
          saving
          parse_slow_books(1)
          WriteLibrary.stubs(:call).raises(RuntimeError, "save broke")
          ::Books::GoodreadsImport.any_instance.stubs(:update!).raises(ActiveRecord::StatementInvalid, "count broke")

          error = assert_raises(StandardError) { ResolveImport.call(import: @import) }

          assert_equal "save broke", error.message
        end
      end
    end
  end
end
