require "test_helper"

module Services
  module Books
    module GoodreadsImports
      class RunImportTest < ActiveSupport::TestCase
        include GoodreadsImportHelper
        include ActionMailer::TestHelper

        setup do
          stub_resolution_services
          ::Books::ReadingGoals::PurgeCachedPagesJob.stubs(:perform_async)
          @user = User.create!(email: "runner@example.com", role: :user, email_verified: false)
          @book = books_books(:war_and_peace)
        end

        def start(bytes)
          @user.goodreads_imports.create!(status: :queued).tap do |import|
            import.file.attach(io: StringIO.new(bytes), filename: "export.csv", content_type: "text/csv", identify: false)
          end
        end

        def cached_row(book)
          title = "Run Import #{book.id}"
          goodreads_edition(title: title, primary_author: "Leo Tolstoy", goodreads_book_id: 77_000_000 + book.id,
            book: book, resolution: :matched, resolved_at: Time.current)
          {"Book Id" => (77_000_000 + book.id).to_s, "Title" => title, "Author" => "Leo Tolstoy", "Exclusive Shelf" => "read"}
        end

        test "a queued import is parsed, resolved, written and completed, and the admin is told" do
          import = start(goodreads_csv(cached_row(@book)))

          assert_enqueued_email_with AdminMailer, :goodreads_import_finished, args: [import] do
            assert_equal :complete, RunImport.call(import: import).data[:outcome]
          end

          import.reload
          assert_equal "complete", import.status
          assert import.started_at.present? && import.finished_at.present?
          assert_equal [1, 1], [import.rows_count, import.matched_count]
          assert import.rows.sole.applied?
        end

        test "a file with a date far outside the years and a shelf named with hyphens only completes, the date blank and the shelf ignored" do
          row = cached_row(@book).merge("Date Added" => "300000/01/01", "Bookshelves" => "-, --")
          import = start(goodreads_csv(row))

          assert_equal :complete, RunImport.call(import: import).data[:outcome]

          saved = import.rows.sole
          assert_equal [true, nil, []], [saved.applied?, saved.date_added, ::Books::UserList.custom.where(user: @user).to_a]
        end

        test "an import handed back by a shutdown mid-resolve completes on the pushed-back run" do
          import = start(goodreads_csv(cached_row(@book)))
          ResolveImport.stubs(:call).raises(::Sidekiq::Shutdown)
          pushed = []
          ::Books::Goodreads::RunImportJob.stubs(:perform_async).with { |*args| pushed << args }

          assert_raises(::Sidekiq::Shutdown) { ::Books::Goodreads::RunImportJob.new.perform(import.id, 0) }
          assert_equal "queued", import.reload.status
          assert_equal 1, import.rows.count
          assert_equal [[import.id, 1]], pushed

          ResolveImport.unstub(:call)
          # Sidekiq's own pushed-back copy carries the old number and claims nothing.
          ::Books::Goodreads::RunImportJob.new.perform(import.id, 0)
          assert_equal "queued", import.reload.status
          ::Books::Goodreads::RunImportJob.new.perform(*pushed.first)

          import.reload
          assert_equal ["complete", 1, 1], [import.status, import.rows.count, import.matched_count]
        end

        test "a shutdown passes through the run without failing the import" do
          import = start(goodreads_csv(cached_row(@book)))
          ResolveImport.stubs(:call).raises(::Sidekiq::Shutdown)

          assert_raises(::Sidekiq::Shutdown) { RunImport.call(import: import) }
          assert_equal ["resolving", nil], import.reload.slice(:status, :error).values
        end

        test "an import that is not queued or verifying is left alone" do
          import = start(goodreads_csv(cached_row(@book)))
          import.update!(status: :resolving)

          assert_equal :not_claimed, RunImport.call(import: import).data[:outcome]
          assert_equal 0, import.rows.count
        end

        test "an unreadable file fails the import with the reason and tells the admin" do
          import = start("PK\x03\x04 not a csv".b)

          assert_enqueued_emails 1 do
            assert_equal :failed, RunImport.call(import: import).data[:outcome]
          end
          assert_equal "failed", import.reload.status
          assert_match(/Goodreads export/, import.error)
        end

        test "an import with an edition waiting on Goodreads waits in verifying, then completes on resume" do
          waiting = goodreads_edition(title: "Waiting Book", primary_author: "Anna Brenner", goodreads_book_id: 88_000_001,
            verification: :pending)
          import = start(goodreads_csv({"Book Id" => "88000001", "Title" => "Waiting Book", "Author" => "Anna Brenner",
            "Exclusive Shelf" => "to-read"}))

          assert_equal :verifying, RunImport.call(import: import).data[:outcome]
          assert_equal "verifying", import.reload.status

          waiting.update!(verification: :verified, book: @book, resolution: :created, resolved_at: Time.current)
          assert_equal :complete, RunImport.call(import: import).data[:outcome]
          assert import.reload.complete?
        end

        # Another import's run wrote a match onto an edition it had loaded before this
        # import sent the edition to wait, and left it marked as waiting.
        test "an import waiting on an edition that has a book but still reads as pending is resumed, and writes the row" do
          ::Books::PurgeShowPagesJob.stubs(:perform_async)
          edition = goodreads_edition(title: "Stuck Book", primary_author: "Anna Brenner", goodreads_book_id: 88_000_030,
            verification: :pending, book: @book, resolution: :matched, resolved_at: Time.current, lookup_after: 1.hour.from_now)
          import = @user.goodreads_imports.create!(status: :verifying)
          row = import.rows.create!(row_number: 1, goodreads_edition: edition, exclusive_shelf: "read")
          ::Books::Goodreads::RunImportJob.expects(:perform_async).with(import.id, anything).once

          RunImport.resume_waiting(goodreads_book_id: 88_000_030)

          assert_equal :complete, RunImport.call(import: import).data[:outcome]
          assert_equal ["complete", "applied"], [import.reload.status, row.reload.outcome]
        end

        test "a match written over another import's wait lets that import finish" do
          ::Books::PurgeShowPagesJob.stubs(:perform_async)
          edition = goodreads_edition(title: "War and Peace", primary_author: "Leo Tolstoy", original_publication_year: 1869,
            goodreads_book_id: 88_000_031)
          reader = User.create!(email: "waiting-reader@example.com", role: :user, email_verified: false)
          waiting = reader.goodreads_imports.create!(status: :verifying)
          waiting.rows.create!(row_number: 1, goodreads_edition: edition, exclusive_shelf: "read")
          # The edition is loaded as not waiting; before the finder answers, the other import sends it to wait.
          real = ::DataImporters::Books::Book::Finder.new
          racing = Object.new
          racing.define_singleton_method(:call) do |**options|
            real.call(**options).tap do
              ::Books::GoodreadsEdition.where(id: edition.id).update_all(verification: 1, pending_import_id: waiting.id,
                lookup_requested_at: Time.current, lookup_after: 1.day.from_now)
            end
          end
          import = @user.goodreads_imports.create!(status: :resolving)
          import.rows.create!(row_number: 1, goodreads_edition: edition, exclusive_shelf: "read")
          pushed = []
          ::Books::Goodreads::RunImportJob.stubs(:perform_async).with { |*args| pushed << args }

          ResolveImport.call(import: import, finder: racing)

          assert_equal [[waiting.id, waiting.run_number]], pushed
          assert_equal :complete, RunImport.call(import: waiting).data[:outcome]
          assert_equal ["complete", "applied"], [waiting.reload.status, waiting.rows.sole.outcome]
        end

        def waiting_import(book_id:, title:, user: @user)
          goodreads_edition(title: title, primary_author: "Anna Brenner", goodreads_book_id: book_id, verification: :pending)
          import = user.goodreads_imports.create!(status: :queued)
          import.file.attach(io: StringIO.new(goodreads_csv({"Book Id" => book_id.to_s, "Title" => title, "Author" => "Anna Brenner",
            "Exclusive Shelf" => "read"})), filename: "export.csv", content_type: "text/csv", identify: false)
          assert_equal :verifying, RunImport.call(import: import).data[:outcome]
          import
        end

        test "an import whose last waiting book is set aside completes" do
          import = waiting_import(book_id: 88_000_020, title: "Given Up")
          SetAside.call(rows: import.rows, detail: "could not be checked with Goodreads")
          ::Books::Goodreads::RunImportJob.expects(:perform_async).with(import.id, anything)

          RunImport.resume_waiting(goodreads_book_id: 88_000_020)

          assert_equal :complete, RunImport.call(import: import).data[:outcome]
          assert_equal ["complete", "unchecked"], [import.reload.status, import.rows.sole.outcome]
        end

        test "a set-aside row is not written when its edition settles later for someone else" do
          ::Books::PurgeShowPagesJob.stubs(:perform_async)
          first = waiting_import(book_id: 88_000_021, title: "Shared Book")
          other = User.create!(email: "other-reader@example.com", role: :user, email_verified: false)
          second = other.goodreads_imports.create!(status: :verifying)
          edition = ::Books::GoodreadsEdition.find_by!(goodreads_book_id: 88_000_021)
          second.rows.create!(row_number: 1, goodreads_edition: edition, exclusive_shelf: "read")
          SetAside.call(rows: first.rows, detail: "could not be checked with Goodreads")
          SettleEdition.call(edition: edition.reload, page: goodreads_page(goodreads_book_id: 88_000_021, title: "Shared Book"))

          assert_equal :complete, RunImport.call(import: first).data[:outcome]

          assert_equal [@user.id, "unchecked"], [first.user_id, first.rows.sole.outcome]
          assert_empty ::UserListItem.where(user_list: ::Books::UserList.where(user: @user), listable: edition.reload.book)
          assert_equal [edition.book], second.records.where(record_type: "Books::Book").map(&:record)
        end

        test "an import completes without waiting for an edition another import still waits on, once its own row is set aside" do
          first = waiting_import(book_id: 88_000_022, title: "Kept Waiting")
          other = User.create!(email: "still-waiting@example.com", role: :user, email_verified: false)
          second = other.goodreads_imports.create!(status: :verifying)
          edition = ::Books::GoodreadsEdition.find_by!(goodreads_book_id: 88_000_022)
          second.rows.create!(row_number: 1, goodreads_edition: edition, exclusive_shelf: "read")
          SetAside.call(rows: first.rows, detail: "could not be checked with Goodreads")

          assert_equal :complete, RunImport.call(import: first).data[:outcome]

          assert_equal [true, second.id], [edition.reload.verification_pending?, edition.pending_import_id]
        end

        test "a verifying import is resumed once its rows that still wait were set aside, even if another import holds the edition" do
          import = @user.goodreads_imports.create!(status: :verifying)
          edition = goodreads_edition(title: "Handed On", verification: :pending)
          import.rows.create!(row_number: 1, goodreads_edition: edition, outcome: :unchecked)
          ::Books::Goodreads::RunImportJob.expects(:perform_async).with(import.id, anything).once

          RunImport.resume_waiting
        end

        test "an edition settled between resolve and verifying does not strand the import" do
          waiting = goodreads_edition(title: "Racing Book", primary_author: "Anna Brenner", goodreads_book_id: 88_000_002,
            verification: :pending)
          import = start(goodreads_csv({"Book Id" => "88000002", "Title" => "Racing Book", "Author" => "Anna Brenner",
            "Exclusive Shelf" => "to-read"}))
          # The settle commits after the first check, before the import is verifying.
          RunImport.any_instance.stubs(:waiting?).returns(true).then.returns(false)
          waiting.update!(verification: :verified, book: @book, resolution: :created, resolved_at: Time.current)

          assert_equal :complete, RunImport.call(import: import).data[:outcome]
        end

        test "a row settled before the library was finished is written by another save before the import completes" do
          import = start(goodreads_csv(cached_row(@book)))
          unfinished = FinishLibrary::Result.new(success?: true, data: {finished: false}, errors: [])
          finished = FinishLibrary::Result.new(success?: true, data: {finished: true}, errors: [])
          FinishLibrary.stubs(:call).returns(unfinished).then.returns(finished)
          ResolveImport.stubs(:call).returns(ResolveImport::Result.new(success?: true, data: {finished: true}, errors: []))
          SaveSettled.expects(:call).with(import: import, heartbeat: true).twice

          assert_equal :complete, RunImport.call(import: import).data[:outcome]
        end

        test "a run whose import was taken from it (rejected or rerun) stops without writing or overwriting" do
          import = start(goodreads_csv(cached_row(@book)))
          # An admin rejects the stuck import while this run is resolving.
          ResolveImport.stubs(:call).with { |**| import.class.where(id: import.id).update_all(status: import.class.statuses[:failed]) }
            .returns(ResolveImport::Result.new(success?: true, data: {finished: true}, errors: []))
          SaveSettled.expects(:call).never

          assert_no_enqueued_emails do
            assert_equal :superseded, RunImport.call(import: import).data[:outcome]
          end
          assert_equal "failed", import.reload.status
        end

        test "a run whose import is rejected under it writes nothing more" do
          ::Books::PurgeShowPagesJob.stubs(:perform_async)
          goodreads_page(goodreads_book_id: 90_000_001)
          goodreads_page(goodreads_book_id: 90_000_002, title: "The Second Year", authors: [["Beth Carter", "Author"]])
          second = {"Book Id" => "90000002", "Title" => "The Second Year", "Author" => "Beth Carter", "Exclusive Shelf" => "read"}
          import = start(goodreads_csv(QUIET_YEAR_ROW, second))
          real = ::DataImporters::Books::Book::Finder.new
          rejecting = Object.new
          asked = []
          admin = users(:admin_user)
          rejecting.define_singleton_method(:call) do |query:, **options|
            asked << query.title
            # The admin rejects the import while the run is still resolving.
            Revert.call(import: ::Books::GoodreadsImport.find(import.id), reviewer: admin)
            real.call(query: query, **options)
          end
          rejecting.define_singleton_method(:asked) { asked }

          assert_equal :superseded, RunImport.call(import: import, finder: rejecting).data[:outcome]

          import.reload
          assert_equal ["failed", "rejected"], [import.status, import.review_status]
          assert_equal 1, rejecting.asked.size
          assert_equal 0, ::UserListItem.where(user_list_id: ::Books::UserList.where(user: @user).select(:id)).count
          assert_equal ["unchecked"], import.rows.where(row_number: 2).pluck(:outcome)
        end

        test "a replay import sends no email" do
          import = start(goodreads_csv(cached_row(@book)))
          import.update!(source: :legacy_replay, legacy_import_id: 4242)

          assert_no_enqueued_emails { RunImport.call(import: import) }
        end

        test "a finished member import is approved automatically" do
          import = start(goodreads_csv(cached_row(@book)))

          RunImport.call(import: import)

          import.reload
          assert_equal ["complete", "approved"], [import.status, import.review_status]
          assert_nil import.reviewed_by
        end

        # The joke file: a book created unverified by an older import (before
        # imports waited for Goodreads) is never published by the run; nothing
        # but a person may publish it.
        test "a finished import never publishes a book Goodreads did not confirm" do
          ::Books::PurgeShowPagesJob.stubs(:perform_async)
          invented = ::Books::Book.create!(title: "The Invented Almanac", provisional: true)
          import = start(goodreads_csv(
            cached_row(@book),
            {"Book Id" => "88000010", "Title" => "The Invented Almanac", "Author" => "Nobody Real", "Exclusive Shelf" => "read"}
          ))
          goodreads_edition(title: "The Invented Almanac", primary_author: "Nobody Real", goodreads_book_id: 88_000_010,
            book: invented, resolution: :created, verification: :unverified, resolved_at: Time.current)

          RunImport.call(import: import)

          assert_equal ["complete", "pending"], [import.reload.status, import.review_status]
          assert invented.reload.provisional?
          assert_equal 0, WorkflowRun.where(enrichable: invented).count
        end

        test "auto-approval is off when the config says so" do
          config = Rails.application.config.x.goodreads_imports
          previous = config.auto_approve
          config.auto_approve = false
          import = start(goodreads_csv(cached_row(@book)))

          RunImport.call(import: import)

          assert_equal ["complete", "pending"], [import.reload.status, import.review_status]
        ensure
          config.auto_approve = previous
        end

        test "a failed import is not approved" do
          import = start("PK\x03\x04 not a csv".b)

          RunImport.call(import: import)

          assert_equal ["failed", "pending"], [import.reload.status, import.review_status]
        end

        test "a legacy replay import is not approved by the run" do
          import = start(goodreads_csv(cached_row(@book)))
          import.update!(source: :legacy_replay, legacy_import_id: 4242)
          Approve.expects(:call).never

          RunImport.call(import: import)

          assert_equal ["complete", "pending"], [import.reload.status, import.review_status]
        end

        test "an approval that raises leaves the import complete and pending and the run succeeds" do
          import = start(goodreads_csv(cached_row(@book)))
          Approve.stubs(:call).raises(StandardError, "boom")

          result = nil
          assert_enqueued_emails(1) { result = RunImport.call(import: import) }

          assert result.success?
          assert_equal ["complete", "pending"], [import.reload.status, import.review_status]
        end

        test "a member who asked is emailed once their import is done, and not again when it is run again" do
          import = start(goodreads_csv(cached_row(@book)))
          import.update!(email_when_done: true)

          assert_enqueued_email_with(GoodreadsImportMailer, :finished, args: [import]) { RunImport.call(import: import) }

          import.reload.update!(status: :queued)
          assert_enqueued_emails(1) { RunImport.call(import: import) } # the admin's
          assert_equal "complete", import.reload.status
        end

        test "an error while emailing the member changes nothing else" do
          import = start(goodreads_csv(cached_row(@book)))
          import.update!(email_when_done: true)
          GoodreadsImportMailer.stubs(:finished).raises(Redis::CannotConnectError, "mail queue down")

          assert_enqueued_email_with(AdminMailer, :goodreads_import_finished, args: [import]) { RunImport.call(import: import) }

          assert_equal ["complete", "approved"], [import.reload.status, import.review_status]
        end

        test "an error while telling the admin does not keep the finished import from being approved" do
          import = start(goodreads_csv(cached_row(@book)))
          AdminMailer.stubs(:goodreads_import_finished).raises(Redis::CannotConnectError, "mail queue down")

          RunImport.call(import: import)

          assert_equal ["complete", "approved"], [import.reload.status, import.review_status]
        end

        test "resume_waiting queues verifying imports with nothing pending" do
          ready = @user.goodreads_imports.create!(status: :verifying)
          other = User.create!(email: "waiter@example.com", role: :user, email_verified: false)
          still = other.goodreads_imports.create!(status: :verifying)
          still.rows.create!(row_number: 1, goodreads_edition: goodreads_edition(title: "Still Waiting", verification: :pending))
          ::Books::Goodreads::RunImportJob.expects(:perform_async).with(ready.id, anything).once
          ::Books::Goodreads::RunImportJob.expects(:perform_async).with(still.id, anything).never

          RunImport.resume_waiting
        end

        test "resume_waiting logs one import's error and still queues the others" do
          bad = @user.goodreads_imports.create!(status: :verifying)
          good = User.create!(email: "resume-good@example.com", role: :user, email_verified: false)
            .goodreads_imports.create!(status: :verifying)
          ::Books::Goodreads::RunImportJob.stubs(:perform_async).with(bad.id, anything).raises(RuntimeError, "redis down")
          ::Books::Goodreads::RunImportJob.expects(:perform_async).with(good.id, anything).once

          RunImport.resume_waiting
        end

        test "resume_waiting by Goodreads id looks only at imports naming it" do
          ready = @user.goodreads_imports.create!(status: :verifying)
          ready.rows.create!(row_number: 1, goodreads_edition: goodreads_edition(title: "Settled", goodreads_book_id: 88_000_003))
          ::Books::Goodreads::RunImportJob.expects(:perform_async).with(ready.id, anything).once

          RunImport.resume_waiting(goodreads_book_id: 88_000_003)
          RunImport.resume_waiting(goodreads_book_id: 1)
        end

        # A finder that raises for the named titles (the AI service is down)
        # and counts how often it was asked.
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

        QUIET_YEAR_ROW = {"Book Id" => "90000001", "Title" => "The Quiet Year", "Author" => "Anna Brenner", "Exclusive Shelf" => "read"}.freeze

        def quiet_year_import
          ::Books::PurgeShowPagesJob.stubs(:perform_async)
          # The page is cached, so a match that works creates the book at once.
          goodreads_page(goodreads_book_id: 90_000_001)
          start(goodreads_csv(QUIET_YEAR_ROW))
        end

        test "a match that fails once is tried again and the book is imported" do
          freeze_time
          import = quiet_year_import
          ::Books::Goodreads::RunImportJob.expects(:perform_in).with(600, import.id, anything).once

          assert_equal :verifying, RunImport.call(import: import, finder: down_finder("The Quiet Year")).data[:outcome]

          row = import.rows.sole
          assert_equal ["verifying", "pending", 10.minutes.from_now], [import.reload.status, row.outcome, row.retry_at]

          travel 10.minutes
          assert_equal :complete, RunImport.call(import: import).data[:outcome]

          assert_equal ["complete", "applied", nil, nil], [import.reload.status, row.reload.outcome, row.error, row.retry_at]
        end

        test "a match that keeps failing is set aside after four tries, and the import completes" do
          freeze_time
          import = quiet_year_import
          finder = down_finder("The Quiet Year")
          queued = []
          ::Books::Goodreads::RunImportJob.stubs(:perform_in).with { |delay, *| queued << delay }

          outcomes = Array.new(4) do
            result = RunImport.call(import: import, finder: finder).data[:outcome]
            travel_to import.rows.sole.retry_at if import.rows.sole.retry_at
            result
          end

          row = import.rows.sole
          assert_equal %i[verifying verifying verifying complete], outcomes
          assert_equal [600, 7200, 79_200], queued
          assert_equal ["complete", "unchecked", "could not be matched", 4], [import.reload.status, row.outcome, row.outcome_detail, row.match_failures]
          assert_equal 4, finder.calls["The Quiet Year"]
        end

        test "a row waiting for its retry is not tried again before its time, and the run waits for it again" do
          freeze_time
          import = quiet_year_import
          finder = down_finder("The Quiet Year")
          ::Books::Goodreads::RunImportJob.expects(:perform_in).with(600, import.id, anything).once
          RunImport.call(import: import, finder: finder)

          travel 5.minutes
          ::Books::Goodreads::RunImportJob.expects(:perform_in).with(300, import.id, anything).once
          assert_equal :verifying, RunImport.call(import: import, finder: finder).data[:outcome]

          assert_equal [1, "verifying"], [finder.calls["The Quiet Year"], import.reload.status]
        end

        test "a retry that comes due runs even while other books wait for Goodreads, and the import goes back to waiting" do
          freeze_time
          ::Books::PurgeShowPagesJob.stubs(:perform_async)
          goodreads_page(goodreads_book_id: 90_000_001)
          import = start(goodreads_csv(QUIET_YEAR_ROW,
            {"Book Id" => "90000002", "Title" => "The Loud Year", "Author" => "Anna Brenner", "Exclusive Shelf" => "read"}))
          ::Books::Goodreads::RunImportJob.expects(:perform_in).with(600, import.id, anything).once

          assert_equal :verifying, RunImport.call(import: import, finder: down_finder("The Quiet Year")).data[:outcome]
          loud = import.rows.joins(:goodreads_edition).find_by!(books_goodreads_editions: {title: "The Loud Year"})
          assert loud.goodreads_edition.verification_pending?

          travel 10.minutes
          assert_equal :verifying, RunImport.call(import: import).data[:outcome]

          quiet = import.rows.joins(:goodreads_edition).find_by!(books_goodreads_editions: {title: "The Quiet Year"})
          assert_equal ["verifying", nil, true], [import.reload.status, quiet.retry_at, quiet.goodreads_edition.reload.resolved_at.present?]
        end

        test "a run that fails is queued again with no email, and fails for good the fourth time" do
          freeze_time
          import = start(goodreads_csv(cached_row(@book)))
          ResolveImport.stubs(:call).raises(RuntimeError, "boom")
          waits = []
          ::Books::Goodreads::RunImportJob.stubs(:perform_in).with { |delay, id, _| waits << [delay, id] }

          assert_enqueued_emails 0 do
            3.times do |index|
              assert_equal :retry_queued, RunImport.call(import: import).data[:outcome]
              import.reload
              assert_equal ["queued", index + 1, "RuntimeError: boom"], [import.status, import.run_failures, import.error]
              assert_nil import.finished_at
              travel_to import.retry_at
            end
          end
          assert_equal [[600, import.id], [3600, import.id], [21_600, import.id]], waits

          assert_enqueued_emails 1 do
            assert_equal :failed, RunImport.call(import: import).data[:outcome]
          end
          assert_equal ["failed", 3], [import.reload.status, import.run_failures]
          assert_equal 3, waits.size
        end

        test "a run that fails once and then works completes, and the failures are forgotten" do
          freeze_time
          import = start(goodreads_csv(cached_row(@book)))
          ResolveImport.stubs(:call).raises(RuntimeError, "boom")
          ::Books::Goodreads::RunImportJob.stubs(:perform_in)
          RunImport.call(import: import)
          ResolveImport.unstub(:call)
          travel 10.minutes

          assert_equal :complete, RunImport.call(import: import).data[:outcome]

          import.reload
          assert_equal ["complete", 0, nil, nil], [import.status, import.run_failures, import.retry_at, import.error]
        end

        test "an import that waits again after a run that failed forgets the failures too" do
          import = start(goodreads_csv({"Book Id" => "88000050", "Title" => "Waiting Again", "Author" => "Anna Brenner"}))
          import.update!(run_failures: 2)
          goodreads_edition(title: "Waiting Again", goodreads_book_id: 88_000_050, verification: :pending)

          assert_equal :verifying, RunImport.call(import: import).data[:outcome]
          assert_equal 0, import.reload.run_failures
        end

        test "an unreadable file fails at once, with no retry queued" do
          import = start("PK\x03\x04 not a csv".b)
          ::Books::Goodreads::RunImportJob.expects(:perform_in).never

          assert_enqueued_emails 1 do
            assert_equal :failed, RunImport.call(import: import).data[:outcome]
          end

          assert_equal ["failed", 0, nil], import.reload.slice(:status, :run_failures, :retry_at).values
        end

        test "a retry that cannot be scheduled leaves the import queued with its retry time for the sweep" do
          import = start(goodreads_csv(cached_row(@book)))
          ResolveImport.stubs(:call).raises(RuntimeError, "boom")
          ::Books::Goodreads::RunImportJob.stubs(:perform_in).raises(RuntimeError, "redis down")

          assert_equal :retry_queued, RunImport.call(import: import).data[:outcome]
          assert_equal "queued", import.reload.status
          assert import.retry_at.present?
        end

        test "claiming a queued import clears its retry time" do
          import = start(goodreads_csv(cached_row(@book)))
          import.update!(retry_at: 1.minute.ago, run_failures: 1)
          ResolveImport.stubs(:call).raises(::Sidekiq::Shutdown)

          assert_raises(::Sidekiq::Shutdown) { RunImport.call(import: import) }

          assert_nil import.reload.retry_at
        end

        test "a run that fails after the admin rejected or reran the import changes nothing and queues nothing" do
          import = start(goodreads_csv(cached_row(@book)))
          ResolveImport.stubs(:call).with { |**| import.class.where(id: import.id).update_all(status: import.class.statuses[:complete]) }
            .raises(RuntimeError, "boom")
          ::Books::Goodreads::RunImportJob.expects(:perform_in).never

          RunImport.call(import: import)

          assert_equal ["complete", 0], import.reload.slice(:status, :run_failures).values
        end

        test "spare jobs at the moment of a failure claim nothing, and the run happens once its time has come" do
          freeze_time
          import = start(goodreads_csv(cached_row(@book)))
          ResolveImport.stubs(:call).raises(RuntimeError, "boom")
          ::Books::Goodreads::RunImportJob.stubs(:perform_in)
          assert_equal :retry_queued, RunImport.call(import: import).data[:outcome]

          3.times { assert_equal :not_claimed, RunImport.call(import: import).data[:outcome] }
          assert_equal ["queued", 1], import.reload.slice(:status, :run_failures).values

          ResolveImport.unstub(:call)
          travel 10.minutes
          assert_equal :complete, RunImport.call(import: import).data[:outcome]
        end

        test "a run that was taken over and then fails changes nothing and sends nothing" do
          import = start(goodreads_csv(cached_row(@book)))
          # A newer run holds the import in writing while this one fails in resolving.
          ResolveImport.stubs(:call).with { |**| import.class.where(id: import.id).update_all(status: import.class.statuses[:writing]) }
            .raises(RuntimeError, "boom")
          ::Books::Goodreads::RunImportJob.expects(:perform_in).never

          assert_no_enqueued_emails { RunImport.call(import: import) }

          assert_equal ["writing", 0, nil], import.reload.slice(:status, :run_failures, :retry_at).values
        end

        # A finder that takes `minutes` of the clock for every book it is asked
        # about, and counts the books.
        def slow_finder(minutes)
          real = ::DataImporters::Books::Book::Finder.new
          counter = []
          clock = self
          finder = Object.new
          finder.define_singleton_method(:calls) { counter }
          finder.define_singleton_method(:call) do |query:, **options|
            counter << query.title
            clock.travel minutes.minutes
            real.call(query: query, **options)
          end
          finder
        end

        def slow_import(count)
          ::Books::PurgeShowPagesJob.stubs(:perform_async)
          # Sidekiq runs inline in tests: a hand-back would run the next slice at once.
          ::Books::Goodreads::RunImportJob.stubs(:perform_async)
          rows = Array.new(count) do |index|
            id = 91_000_000 + index
            title = "Slow Book #{index}"
            goodreads_page(goodreads_book_id: id, title: title)
            {"Book Id" => id.to_s, "Title" => title, "Author" => "Anna Brenner", "Exclusive Shelf" => "read"}
          end
          start(goodreads_csv(*rows))
        end

        test "a run past its slice hands the import back and the next run carries on" do
          freeze_time
          import = slow_import(3)
          import.update!(run_failures: 2)
          finder = slow_finder(3)
          ::Books::Goodreads::RunImportJob.expects(:perform_async).with(import.id, anything).once

          first = RunImport.call(import: import, finder: finder)

          assert_equal [:handed_back, true], [first.data[:outcome], first.success?]
          import.reload
          assert_equal ["queued", 0], [import.status, import.run_failures]
          assert import.retry_at <= Time.current
          assert_equal 2, finder.calls.size

          assert_equal :complete, RunImport.call(import: import, finder: finder).data[:outcome]
          assert_equal ["complete", 3], [import.reload.status, import.created_count]
          assert_equal 3, finder.calls.size
        end

        test "a handed-back import does not read its file again" do
          import = slow_import(2)
          RunImport.call(import: import, finder: slow_finder(6))
          assert_equal "queued", import.reload.status

          ::Books::Goodreads::ExportFile.expects(:parse).never

          assert_equal :complete, RunImport.call(import: import, finder: slow_finder(0)).data[:outcome]
        end

        test "an import whose run died while parsing reads its file again and ends with every row" do
          import = slow_import(3)
          first = ::Books::Goodreads::ExportFile.parse(import.file.download).data[:rows].first
          ParseRows.call(import: import, rows: [first])
          import.update!(status: :queued, rows_count: 0)
          assert_equal 1, import.rows.count
          parsed = ::Books::Goodreads::ExportFile.parse(import.file.download)
          ::Books::Goodreads::ExportFile.expects(:parse).once.returns(parsed)

          RunImport.call(import: import)

          assert_equal [3, 3], [import.reload.rows.count, import.rows_count]
        end

        test "at least one edition is resolved per run, however slow" do
          import = slow_import(2)
          finder = slow_finder(60)

          assert_equal :handed_back, RunImport.call(import: import, finder: finder).data[:outcome]
          assert_equal 1, finder.calls.size
        end

        test "a run that reaches its slice on the last edition finishes the import" do
          import = slow_import(2)
          finder = slow_finder(3)

          assert_equal :complete, RunImport.call(import: import, finder: finder).data[:outcome]
        end

        test "a hand-back whose job cannot be queued still hands the import back" do
          import = slow_import(2)
          ::Books::Goodreads::RunImportJob.stubs(:perform_async).raises(RuntimeError, "redis down")

          assert_equal :handed_back, RunImport.call(import: import, finder: slow_finder(6)).data[:outcome]
          assert_equal ["queued", nil], import.reload.slice(:status, :error).values
        end

        test "a hand-back of an import an admin changed meanwhile leaves it alone" do
          import = slow_import(2)
          ResolveImport.stubs(:call).with { import.class.where(id: import.id).update_all(status: import.class.statuses[:failed]) }
            .returns(ResolveImport::Result.new(success?: true, data: {finished: false}, errors: []))
          ::Books::Goodreads::RunImportJob.expects(:perform_async).never

          assert_equal :superseded, RunImport.call(import: import).data[:outcome]
          assert_equal "failed", import.reload.status
        end

        test "an edition that has its book but is still marked as waiting for a page no longer holds its import" do
          waiting = goodreads_edition(title: "Given A Book", primary_author: "Anna Brenner", goodreads_book_id: 88_000_030,
            verification: :pending, lookup_requested_at: Time.current, lookup_after: 1.hour.from_now)
          import = start(goodreads_csv({"Book Id" => "88000030", "Title" => "Given A Book", "Author" => "Anna Brenner",
            "Exclusive Shelf" => "read"}))
          assert_equal :verifying, RunImport.call(import: import).data[:outcome]
          waiting.update!(book: @book, resolution: :matched, resolved_at: Time.current)

          assert_equal :cached, SettleEdition.call(edition: waiting.reload, page: nil).data[:outcome]
          assert_equal [true, nil, nil], [waiting.reload.verification_not_needed?, waiting.lookup_requested_at, waiting.lookup_after]

          assert_equal :complete, RunImport.call(import: import).data[:outcome]
        end

        def take_away(import)
          import.class.where(id: import.id).update_all("run_number = run_number + 1")
        end

        def number_of(import)
          import.class.where(id: import.id).pick(:run_number)
        end

        test "a slice that starts from verifying hands back to queued and the next run carries on" do
          import = slow_import(3)
          ParseRows.call(import: import, rows: ::Books::Goodreads::ExportFile.parse(import.file.download).data[:rows])
          import.update!(status: :verifying)
          finder = slow_finder(6)
          ::Books::Goodreads::RunImportJob.expects(:perform_async).with(import.id, 1).once

          assert_equal :handed_back, RunImport.call(import: import, finder: finder).data[:outcome]
          assert_equal [1, "queued"], [finder.calls.size, import.reload.status]

          assert_equal :complete, RunImport.call(import: import, finder: slow_finder(0)).data[:outcome]
        end

        test "a spare job with the number of a run that already claimed, or an older one, claims nothing" do
          import = slow_import(2)
          number = number_of(import)
          assert_equal :handed_back, RunImport.call(import: import, finder: slow_finder(6), run_number: number).data[:outcome]
          assert_equal [number + 1, "queued"], [number_of(import), import.reload.status]

          assert_equal :not_claimed, RunImport.call(import: import, finder: slow_finder(0), run_number: number).data[:outcome]
          assert_equal :not_claimed, RunImport.call(import: import, finder: slow_finder(0), run_number: number - 1).data[:outcome]
          assert_equal "queued", import.reload.status

          assert_equal :complete, RunImport.call(import: import, finder: slow_finder(0), run_number: number + 1).data[:outcome]
          assert_equal number + 2, number_of(import)
        end

        test "a job with no number takes the import as it is" do
          import = slow_import(1)
          import.class.where(id: import.id).update_all(run_number: 5)

          ::Books::Goodreads::RunImportJob.new.perform(import.id)
          assert_equal "complete", import.reload.status
        end

        test "a run whose import was taken away while it parsed changes nothing, queues nothing and sends nothing" do
          import = slow_import(1)
          ParseRows.stubs(:call).with { take_away(import) }
          ::Books::Goodreads::RunImportJob.expects(:perform_async).never
          ::Books::Goodreads::RunImportJob.expects(:perform_in).never

          assert_no_enqueued_emails do
            assert_equal :superseded, RunImport.call(import: import).data[:outcome]
          end
          assert_equal ["parsing", 0], import.reload.slice(:status, :run_failures).values
        end

        test "a run whose import was taken away while it resolved hands nothing back" do
          import = slow_import(1)
          ResolveImport.stubs(:call).with { take_away(import) }
            .returns(ResolveImport::Result.new(success?: true, data: {finished: false}, errors: []))
          ::Books::Goodreads::RunImportJob.expects(:perform_async).never

          assert_equal :superseded, RunImport.call(import: import).data[:outcome]
          assert_equal "resolving", import.reload.status
        end

        test "a run whose import was taken away while it wrote does not finish it or send the email" do
          import = slow_import(1)
          ResolveImport.stubs(:call).returns(ResolveImport::Result.new(success?: true, data: {finished: true}, errors: []))
          SaveSettled.stubs(:call).with { take_away(import) }
          ::Books::Goodreads::RunImportJob.expects(:perform_async).never

          assert_no_enqueued_emails do
            assert_equal :superseded, RunImport.call(import: import).data[:outcome]
          end
          assert_equal ["writing", nil], import.reload.slice(:status, :finished_at).values
        end

        test "a run whose import was taken away and then fails counts no failure and queues no retry" do
          import = slow_import(1)
          ResolveImport.stubs(:call).with { take_away(import) }.raises(RuntimeError, "boom")
          ::Books::Goodreads::RunImportJob.expects(:perform_in).never

          assert_no_enqueued_emails { RunImport.call(import: import) }
          assert_equal ["resolving", 0, nil], import.reload.slice(:status, :run_failures, :error).values
        end

        test "a run that waits in verifying queues its match retry with the number it holds" do
          freeze_time
          import = quiet_year_import
          number = number_of(import)
          ::Books::Goodreads::RunImportJob.expects(:perform_in).with(600, import.id, number + 1).once

          RunImport.call(import: import, finder: down_finder("The Quiet Year"))
        end

        test "an import that goes to verifying has its matched books on the lists while it waits" do
          goodreads_edition(title: "Waiting Book", primary_author: "Anna Brenner", goodreads_book_id: 88_000_040, verification: :pending)
          import = start(goodreads_csv(cached_row(@book), {"Book Id" => "88000040", "Title" => "Waiting Book", "Author" => "Anna Brenner",
            "Exclusive Shelf" => "to-read"}))

          assert_equal :verifying, RunImport.call(import: import).data[:outcome]

          assert_equal [@book.id], ::Books::UserList.find_by!(user: @user, list_type: :read).user_list_items.pluck(:listable_id)
          assert_equal ["applied", "pending"], import.rows.order(:row_number).map(&:outcome)
        end

        test "an error while saving takes the run's retry, and the retry completes with the library of a clean run" do
          freeze_time
          import = start(goodreads_csv(cached_row(@book)))
          ::Books::Goodreads::RunImportJob.stubs(:perform_in)
          WriteLibrary.stubs(:call).raises(RuntimeError, "save broke")

          assert_equal :retry_queued, RunImport.call(import: import).data[:outcome]
          assert_equal ["queued", 1, "RuntimeError: save broke"], import.reload.slice(:status, :run_failures, :error).values

          WriteLibrary.unstub(:call)
          travel_to import.retry_at
          assert_equal :complete, RunImport.call(import: import).data[:outcome]

          assert_equal [@book.id], ::Books::UserList.find_by!(user: @user, list_type: :read).user_list_items.pluck(:listable_id)
          assert import.rows.sole.reload.applied?
        end

        test "a library that is never finished fails the run after the bounded rounds and queues its retry" do
          freeze_time
          import = start(goodreads_csv(cached_row(@book)))
          ResolveImport.stubs(:call).returns(ResolveImport::Result.new(success?: true, data: {finished: true}, errors: []))
          ::Books::Goodreads::RunImportJob.expects(:perform_in).with(600, import.id, anything).once
          SaveSettled.expects(:call).times(RunImport::SAVE_ROUNDS)
            .returns(SaveSettled::Result.new(success?: true, data: {books: 0}, errors: []))
          FinishLibrary.expects(:call).times(RunImport::SAVE_ROUNDS)
            .returns(FinishLibrary::Result.new(success?: true, data: {finished: false}, errors: []))

          assert_equal :retry_queued, RunImport.call(import: import).data[:outcome]

          assert_equal ["queued", 1], import.reload.slice(:status, :run_failures).values
          assert_match(/not finished after #{RunImport::SAVE_ROUNDS} saves/o, import.error)
        end
      end
    end
  end
end
