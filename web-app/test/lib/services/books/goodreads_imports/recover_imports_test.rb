# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module GoodreadsImports
      class RecoverImportsTest < ActiveSupport::TestCase
        include GoodreadsImportHelper
        include ActionMailer::TestHelper

        # Sidekiq runs inline in tests: each test names the jobs it expects.
        setup do
          ::Books::Goodreads::RunImportJob.stubs(:perform_async)
          ::Books::Goodreads::FetchPageJob.stubs(:request)
          RunImport.stubs(:resume_waiting)
          stub_fetch_gate
        end

        def import_in(status, updated_at:, user: users(:editor_user), **attributes)
          ::Books::GoodreadsImport.create!(user: user, status: status, **attributes)
            .tap { |import| import.update_column(:updated_at, updated_at) }
        end

        def another_user(name)
          User.create!(email: "#{name}@example.com", role: :user, email_verified: false)
        end

        test "a run quiet for longer than recover_after counts as a failed run and is queued once, after the usual delay" do
          freeze_time
          import = import_in(:resolving, updated_at: 61.minutes.ago)
          # The sweep takes the import from the quiet run: the number goes from 0 to 1, stored and pushed.
          ::Books::Goodreads::RunImportJob.expects(:perform_in).with(600, import.id, 1).once

          RecoverImports.call
          RecoverImports.call

          assert_equal ["queued", 1, 10.minutes.from_now, 1], import.reload.slice(:status, :run_failures, :retry_at, :run_number).values
          assert_match(/went quiet in resolving/, import.error)
        end

        test "a run that goes quiet four times in a row fails the import and tells the admin" do
          freeze_time
          import = import_in(:resolving, updated_at: 61.minutes.ago, run_failures: 3)
          ::Books::Goodreads::RunImportJob.expects(:perform_in).never

          assert_enqueued_emails 1 do
            assert_equal [], RecoverImports.call.data[:requeued]
          end

          assert_equal ["failed", 3, nil], import.reload.slice(:status, :run_failures, :retry_at).values
          assert import.finished_at.present?
        end

        test "a due retry is queued even when the lookup step raises" do
          import = import_in(:queued, updated_at: 1.minute.ago, retry_at: 1.minute.ago)
          import_in(:verifying, updated_at: 1.minute.ago, user: another_user("lookups"))
          RequestLookups.stubs(:call).raises(ActiveRecord::StatementInvalid, "connection lost")
          ::Books::Goodreads::RunImportJob.expects(:perform_async).with(import.id, anything).once

          assert_raises(ActiveRecord::StatementInvalid) { RecoverImports.call }
        end

        def settled_waiting_import(status, user:)
          ::Books::ReadingGoals::PurgeCachedPagesJob.stubs(:perform_async)
          UserLists::EnsureDefaults.call(user: user, domain: :books, existing: [])
          book = ::Books::Book.create!(title: "Settled Later")
          edition = goodreads_edition(goodreads_book_id: 90_000_100 + user.id, signature: "later|#{user.id}", book: book,
            resolution: :matched, verification: :not_needed)
          import = import_in(status, updated_at: 1.hour.ago, user: user)
          import.rows.create!(row_number: 1, goodreads_edition: edition, exclusive_shelf: "read")
          import
        end

        test "saves a settled book nobody saved in a verifying import, before the resume, and leaves updated_at alone" do
          freeze_time
          member = another_user("saved")
          import = settled_waiting_import(:verifying, user: member)
          RunImport.unstub(:resume_waiting)
          saved_before_resume = nil
          RunImport.expects(:resume_waiting).with { saved_before_resume = import.rows.applied.count }

          RecoverImports.call

          assert_equal [1, 1, 1.hour.ago],
            [saved_before_resume, ::Books::UserList.find_by!(user: member, list_type: :read).user_list_items.count, import.reload.updated_at]
        end

        test "does not touch a resolving import's books" do
          member = another_user("resolving")
          import = settled_waiting_import(:resolving, user: member)

          RecoverImports.call

          assert_equal [0, 0], [import.rows.applied.count, ::Books::UserList.where(user: member).sum { |list| list.user_list_items.count }]
        end

        test "a verifying import with no settled row is not looked at, and neither is one waiting on an unsettled edition" do
          import_in(:verifying, updated_at: 1.minute.ago)
          waiting = import_in(:verifying, updated_at: 1.minute.ago, user: another_user("waiting"))
          waiting.rows.create!(row_number: 1, goodreads_edition: goodreads_edition(verification: :pending), exclusive_shelf: "read")
          WriteLibrary.expects(:call).never

          RecoverImports.call
        end

        test "an import with nothing pending left, or that is not a member's, is not saved" do
          saved = settled_waiting_import(:verifying, user: another_user("done"))
          saved.rows.update_all(outcome: ::Books::GoodreadsImportRow.outcomes.fetch(:applied))
          replay = settled_waiting_import(:verifying, user: another_user("replay"))
          replay.update_columns(source: ::Books::GoodreadsImport.sources.fetch(:legacy_replay))
          WriteLibrary.expects(:call).never

          RecoverImports.call
        end

        test "an import with bad data of its own does not keep the others from their books, nor the resumes and the clean-up" do
          bad = settled_waiting_import(:verifying, user: another_user("bad"))
          bad.rows.update_all(date_added: Date.new(300_000, 1, 1))
          good_member = another_user("good")
          good = settled_waiting_import(:verifying, user: good_member)
          RunImport.unstub(:resume_waiting)
          RunImport.expects(:resume_waiting)
          DeleteCreated.expects(:call).never

          RecoverImports.call

          assert_equal [1, 0], [good.rows.applied.count, bad.rows.applied.count]
        end

        test "an error a retry can cure re-raises from the save step" do
          settled_waiting_import(:verifying, user: another_user("deadlock"))
          SaveSettled.stubs(:call).raises(ActiveRecord::Deadlocked, "deadlock detected")

          assert_raises(ActiveRecord::Deadlocked) { RecoverImports.call }
        end

        test "the save comes after the lookups and before the resumes" do
          member = another_user("order")
          settled_waiting_import(:verifying, user: member)
          seen = []
          read = -> { ::Books::UserList.find_by!(user: member, list_type: :read).user_list_items.count }
          RequestLookups.stubs(:call).with { |**| seen << [:lookups, read.call] }
          RunImport.expects(:resume_waiting).with { |**| seen << [:resume, read.call] }

          RecoverImports.call

          assert_equal [[:lookups, 0], [:resume, 1]], seen
        end

        test "one import failing to save does not stop the next" do
          settled_waiting_import(:verifying, user: another_user("failing"))
          settled_waiting_import(:verifying, user: another_user("fine"))
          SaveSettled.expects(:call).twice.raises(RuntimeError, "boom").then.returns(nil)

          assert_nothing_raised { RecoverImports.call }
        end

        test "asks for lookups for every running member import" do
          running = import_in(:verifying, updated_at: 1.minute.ago)
          other = import_in(:verifying, updated_at: 1.minute.ago, user: another_user("other"))
          finished = import_in(:complete, updated_at: 1.minute.ago, user: another_user("done"))
          asked = []
          RequestLookups.stubs(:call).with { |import:, **| asked << import.id }

          RecoverImports.call

          assert_equal [running.id, other.id].sort, asked.sort
          assert_not_includes asked, finished.id
        end

        test "an edition waiting behind a sibling another import asked for is requested again once its time has passed" do
          rejected = import_in(:complete, updated_at: 1.minute.ago, review_status: :rejected)
          running = import_in(:verifying, updated_at: 1.minute.ago, user: another_user("running"))
          first = goodreads_edition(verification: :pending)
          second = goodreads_edition(goodreads_book_id: first.goodreads_book_id, title: "Sibling", signature: "sibling|anna brenner",
            verification: :pending)
          rejected.rows.create!(row_number: 1, goodreads_edition: first)
          running.rows.create!(row_number: 1, goodreads_edition: second)
          first.update!(lookup_requested_at: Time.current)
          RequestLookups.call(import: running)
          travel 30.days
          ::Books::Goodreads::FetchPageJob.expects(:request).with([first.goodreads_book_id]).once

          RecoverImports.call

          assert_equal [Time.current, Time.current], [first.reload.lookup_requested_at, second.reload.lookup_requested_at]
        end

        test "reports the imports it queued" do
          import = import_in(:parsing, updated_at: 2.hours.ago)

          assert_equal [import.id], RecoverImports.call.data[:requeued]
        end

        test "a run that progressed within recover_after is left alone, even past one hung AI call" do
          import = import_in(:resolving, updated_at: 59.minutes.ago)
          ::Books::Goodreads::RunImportJob.expects(:perform_async).never
          ::Books::Goodreads::RunImportJob.expects(:perform_in).never

          RecoverImports.call

          assert_equal "resolving", import.reload.status
        end

        test "only parsing, resolving and writing are handed back; verifying and finished imports are left alone" do
          imports = %i[verifying complete failed].map do |status|
            import_in(status, updated_at: 2.hours.ago, user: another_user("recover-#{status}"))
          end
          ::Books::Goodreads::RunImportJob.expects(:perform_async).never
          ::Books::Goodreads::RunImportJob.expects(:perform_in).never

          RecoverImports.call

          assert_equal %w[verifying complete failed], imports.map { |import| import.reload.status }
        end

        test "a queued import with no retry time is run once it has sat untouched for 10 minutes, and not before" do
          old = import_in(:queued, updated_at: 11.minutes.ago)
          fresh = import_in(:queued, updated_at: 9.minutes.ago, user: another_user("fresh-queued"))
          rejected = import_in(:queued, updated_at: 11.minutes.ago, user: another_user("rejected-queued"), review_status: :rejected)
          ::Books::Goodreads::RunImportJob.expects(:perform_async).with(old.id, anything).once
          ::Books::Goodreads::RunImportJob.expects(:perform_async).with(fresh.id, anything).never
          ::Books::Goodreads::RunImportJob.expects(:perform_async).with(rejected.id, anything).never

          RecoverImports.call
        end

        test "a stopped import's waiting row is set aside by the sweep and the import is then resumed to complete" do
          RunImport.unstub(:resume_waiting)
          import = import_in(:verifying, updated_at: 1.minute.ago, lookups: :stopped)
          # Failed its match once; another import has since sent its edition to Goodreads, where this import cannot ask.
          edition = goodreads_edition(goodreads_book_id: 96_100_001, verification: :pending)
          row = import.rows.create!(row_number: 1, goodreads_edition: edition, retry_at: 1.minute.ago, match_failures: 1)
          ::Books::Goodreads::RunImportJob.expects(:perform_async).with(import.id, anything).once

          RecoverImports.call

          assert_equal "unchecked", row.reload.outcome
          assert_equal :complete, RunImport.call(import: import).data[:outcome]
        end

        test "an import that was never judged, because a shutdown came before the stop rule, is stopped by the sweep and completes" do
          RunImport.unstub(:resume_waiting)
          import = import_in(:verifying, updated_at: 1.minute.ago)
          20.times do |index|
            import.rows.create!(row_number: index + 1, goodreads_edition: goodreads_edition(title: "Parked #{index}", goodreads_book_id: 96_200_000 + index,
              resolution: :parked, verification: :not_found, resolved_at: Time.current))
          end
          5.times do |index|
            import.rows.create!(row_number: 21 + index, goodreads_edition: goodreads_edition(title: "Verified #{index}", goodreads_book_id: 96_200_100 + index,
              book: books_books(:war_and_peace), resolution: :created, verification: :verified, resolved_at: Time.current))
          end
          waiting = import.rows.create!(row_number: 26, goodreads_edition: goodreads_edition(title: "Left Waiting", goodreads_book_id: 96_200_200,
            verification: :pending))
          ::Books::Goodreads::RunImportJob.expects(:perform_async).with(import.id, anything).once

          5.times { RecoverImports.call }

          assert_equal ["stopped", "unchecked"], [import.reload.lookups, waiting.reload.outcome]
          assert_equal :complete, RunImport.call(import: import).data[:outcome]
        end

        def rejected_import_with_book(reviewed_at:, user: another_user("rejected-book"), uses: nil)
          import = import_in(:failed, updated_at: 1.minute.ago, user: user, review_status: :rejected, reviewed_at: reviewed_at)
          book = ::Books::Book.create!(title: "Sweep Created Book #{import.id}", provisional: true)
          author = ::Books::Author.create!(name: "Sweep Author #{import.id}", provisional: true)
          ::Books::BookAuthor.create!(book: book, author: author, position: 1)
          [book, author].each { |record| import.records.create!(record: record, action: :created) }
          edition = goodreads_edition(title: "Sweep Created Book #{import.id}", book: book, resolution: :created, resolved_at: Time.current)
          uses&.rows&.create!(row_number: 1, goodreads_edition: edition)
          [import, book, author]
        end

        test "a book created while its import was being rejected is gone after the next sweep" do
          _import, book, author = rejected_import_with_book(reviewed_at: 1.minute.ago)

          RecoverImports.call

          assert_not ::Books::Book.exists?(book.id)
          assert_not ::Books::Author.exists?(author.id)
        end

        test "the sweep keeps a rejected import's book that another import uses" do
          other = import_in(:complete, updated_at: 1.minute.ago, user: another_user("uses-book"))
          _import, book, author = rejected_import_with_book(reviewed_at: 1.minute.ago, uses: other)

          RecoverImports.call

          assert ::Books::Book.exists?(book.id)
          assert ::Books::Author.exists?(author.id)
        end

        test "the sweep leaves an import rejected more than a day ago alone" do
          _import, book, _author = rejected_import_with_book(reviewed_at: 25.hours.ago)

          RecoverImports.call

          assert ::Books::Book.exists?(book.id)
        end

        test "a rejected replay import is not swept for books" do
          import, book, _author = rejected_import_with_book(reviewed_at: 1.minute.ago)
          import.update_columns(source: ::Books::GoodreadsImport.sources[:legacy_replay], legacy_import_id: 999_010)

          RecoverImports.call

          assert ::Books::Book.exists?(book.id)
        end

        test "one rejected import's error in the book cleanup does not stop the next" do
          first, = rejected_import_with_book(reviewed_at: 1.minute.ago)
          second, = rejected_import_with_book(reviewed_at: 1.minute.ago, user: another_user("second-rejected"))
          DeleteCreated.stubs(:call).with(import: first).raises(RuntimeError, "boom")
          DeleteCreated.expects(:call).with(import: second).once
            .returns(DeleteCreated::Result.new(success?: true, data: {book_ids: [1], author_ids: []}, errors: []))

          assert_equal [second.id], RecoverImports.call.data[:cleaned]
        end

        test "a Postgres error in the book cleanup re-raises" do
          rejected_import_with_book(reviewed_at: 1.minute.ago)
          DeleteCreated.stubs(:call).raises(ActiveRecord::StatementInvalid, "connection lost")

          assert_raises(ActiveRecord::StatementInvalid) { RecoverImports.call }
        end

        test "a replay import is never recovered" do
          import = import_in(:resolving, updated_at: 2.hours.ago, source: :legacy_replay, legacy_import_id: 999_001)
          ::Books::Goodreads::RunImportJob.expects(:perform_async).never
          ::Books::Goodreads::RunImportJob.expects(:perform_in).never

          RecoverImports.call

          assert_equal "resolving", import.reload.status
        end

        test "a rejected import is never recovered" do
          import = import_in(:resolving, updated_at: 2.hours.ago, review_status: :rejected)
          ::Books::Goodreads::RunImportJob.expects(:perform_async).never
          ::Books::Goodreads::RunImportJob.expects(:perform_in).never

          RecoverImports.call

          assert_equal "resolving", import.reload.status
        end

        test "a finishing-legacy import is recovered like an upload" do
          import = import_in(:writing, updated_at: 2.hours.ago, finishes_legacy_import_id: 999_002)
          ::Books::Goodreads::RunImportJob.expects(:perform_in).with(600, import.id, anything).once

          RecoverImports.call
        end

        test "resumes verifying imports with nothing left to wait for" do
          RunImport.expects(:resume_waiting).with

          RecoverImports.call
        end

        test "requests a page for an edition a member import has waited on too long, and only for those" do
          import = import_in(:verifying, updated_at: 1.minute.ago)
          late = goodreads_edition(goodreads_book_id: 96_000_001, verification: :pending)
          recent = goodreads_edition(goodreads_book_id: 96_000_002, verification: :pending)
          orphan = goodreads_edition(goodreads_book_id: 96_000_003, verification: :pending)
          [late, recent].each_with_index { |edition, i| import.rows.create!(row_number: i + 1, goodreads_edition: edition) }
          late.update_column(:lookup_requested_at, 38.hours.ago)
          recent.update_column(:lookup_requested_at, 8.hours.ago)
          orphan.update_column(:lookup_requested_at, 38.hours.ago)
          ::Books::Goodreads::FetchPageJob.expects(:request).with([96_000_001])

          assert_equal [96_000_001], RecoverImports.call.data[:fetches]
        end

        test "a late edition is requested once per waiting window, not on every sweep" do
          import = import_in(:verifying, updated_at: 1.minute.ago)
          late = goodreads_edition(goodreads_book_id: 96_000_005, verification: :pending)
          import.rows.create!(row_number: 1, goodreads_edition: late)
          late.update_column(:lookup_requested_at, 38.hours.ago)
          requested = []
          ::Books::Goodreads::FetchPageJob.stubs(:request).with { |ids| requested << ids }

          RecoverImports.call
          RecoverImports.call

          assert_equal [[96_000_005]], requested
        end

        test "an edition the running import set aside, or only a rejected or stopped import still waits on, gets no request" do
          set_aside = import_in(:verifying, updated_at: 1.minute.ago)
          rejected = import_in(:verifying, updated_at: 1.minute.ago, user: another_user("rejected"), review_status: :rejected)
          stopped = import_in(:verifying, updated_at: 1.minute.ago, user: another_user("stopped"), lookups: :stopped)
          [[set_aside, {outcome: :unchecked}], [rejected, {}], [stopped, {}]].each_with_index do |(import, attributes), index|
            edition = goodreads_edition(goodreads_book_id: 96_000_010 + index, verification: :pending)
            import.rows.create!(row_number: 1, goodreads_edition: edition, **attributes)
            edition.update_column(:lookup_requested_at, 38.hours.ago)
          end
          ::Books::Goodreads::FetchPageJob.expects(:request).never

          assert_empty RecoverImports.call.data[:fetches]
        end

        test "a late edition counts as one failed try and is asked for again at once; an edition made to wait is left alone" do
          freeze_time
          import = import_in(:verifying, updated_at: 1.minute.ago)
          late = goodreads_edition(goodreads_book_id: 96_000_020, verification: :pending)
          told_to_wait = goodreads_edition(goodreads_book_id: 96_000_020, title: "Sibling", signature: "sibling|anna brenner", verification: :pending)
          late_row = import.rows.create!(row_number: 1, goodreads_edition: late)
          import.rows.create!(row_number: 2, goodreads_edition: told_to_wait)
          late.update_column(:lookup_requested_at, 38.hours.ago)
          told_to_wait.update_columns(lookup_after: 1.day.from_now)

          RecoverImports.call

          late.reload
          assert_equal [1, nil, nil], [late_row.reload.lookup_failures, late.lookup_requested_at, late.lookup_after]
          assert_equal [nil, 1.day.from_now], [told_to_wait.reload.lookup_requested_at, told_to_wait.lookup_after]
        end

        test "a late edition is asked for again in the same sweep, so no wait is left for ever" do
          freeze_time
          import = import_in(:verifying, updated_at: 1.minute.ago)
          late = goodreads_edition(goodreads_book_id: 96_000_021, verification: :pending)
          row = import.rows.create!(row_number: 1, goodreads_edition: late)
          late.update_column(:lookup_requested_at, 38.hours.ago)
          ::Books::Goodreads::FetchPageJob.expects(:request).with([96_000_021]).once

          RecoverImports.call

          assert_equal [Time.current, 1], [late.reload.lookup_requested_at, row.reload.lookup_failures]
        end

        test "an edition whose fetch job is lost every time is set aside after the third sweep that finds it late" do
          freeze_time
          import = import_in(:verifying, updated_at: 1.minute.ago)
          late = goodreads_edition(goodreads_book_id: 96_000_022, verification: :pending)
          row = import.rows.create!(row_number: 1, goodreads_edition: late)
          late.update_column(:lookup_requested_at, 38.hours.ago)

          3.times do
            RecoverImports.call
            late.update_column(:lookup_requested_at, 38.hours.ago) if late.reload.verification_pending? && late.lookup_requested_at
          end

          assert_equal ["unchecked", 3], [row.reload.outcome, row.lookup_failures]
        end

        test "one import's error in a step does not stop the others" do
          first = import_in(:verifying, updated_at: 1.minute.ago)
          second = import_in(:verifying, updated_at: 1.minute.ago, user: another_user("second"))
          asked = []
          RequestLookups.stubs(:call).with do |import:, **|
            asked << import.id
            raise "boom" if import.id == first.id

            true
          end

          assert RecoverImports.call.success?
          assert_equal [first.id, second.id].sort, asked.sort
        end

        test "an error handing back one quiet run does not stop the next" do
          bad = import_in(:resolving, updated_at: 2.hours.ago)
          good = import_in(:resolving, updated_at: 2.hours.ago, user: another_user("good"))
          RunFailure.stubs(:call).with { |import_id:, **| import_id == bad.id }.raises(RuntimeError, "boom")
          RunFailure.stubs(:call).with { |import_id:, **| import_id == good.id }.returns(:retry_queued)

          assert_equal [good.id], RecoverImports.call.data[:requeued]
        end

        test "a Postgres error in a step still stops the sweep" do
          import_in(:verifying, updated_at: 1.minute.ago)
          RequestLookups.stubs(:call).raises(ActiveRecord::StatementInvalid, "connection lost")

          assert_raises(ActiveRecord::StatementInvalid) { RecoverImports.call }
        end

        test "a verifying import whose match retry is due is queued, every sweep, and no other is" do
          due = import_in(:verifying, updated_at: 1.minute.ago)
          not_yet = import_in(:verifying, updated_at: 1.minute.ago, user: another_user("not-yet"))
          rejected = import_in(:verifying, updated_at: 1.minute.ago, user: another_user("rejected-retry"), review_status: :rejected)
          [due, not_yet, rejected].zip([1.minute.ago, 1.minute.from_now, 1.minute.ago]).each do |import, retry_at|
            import.rows.create!(row_number: 1, goodreads_edition: goodreads_edition(title: "Retry #{import.id}"), retry_at: retry_at)
          end
          ::Books::Goodreads::RunImportJob.expects(:perform_async).with(due.id, anything).twice

          2.times { RecoverImports.call }
        end

        test "a queued import whose own retry is due is queued, every sweep, and no other is" do
          due = import_in(:queued, updated_at: 1.minute.ago, retry_at: 1.minute.ago)
          not_yet = import_in(:queued, updated_at: 1.minute.ago, user: another_user("queued-later"), retry_at: 1.minute.from_now)
          none = import_in(:queued, updated_at: 1.minute.ago, user: another_user("queued-plain"))
          replay = import_in(:queued, updated_at: 1.minute.ago, user: another_user("queued-replay"), retry_at: 1.minute.ago,
            source: :legacy_replay, legacy_import_id: 999_050)
          ::Books::Goodreads::RunImportJob.expects(:perform_async).with(due.id, anything).twice
          ::Books::Goodreads::RunImportJob.expects(:perform_async).with(not_yet.id, anything).never
          ::Books::Goodreads::RunImportJob.expects(:perform_async).with(none.id, anything).never
          ::Books::Goodreads::RunImportJob.expects(:perform_async).with(replay.id, anything).never

          2.times { RecoverImports.call }
        end

        test "an edition only a finished import names gets no request" do
          import = import_in(:complete, updated_at: 1.minute.ago)
          edition = goodreads_edition(goodreads_book_id: 96_000_004, verification: :pending)
          import.rows.create!(row_number: 1, goodreads_edition: edition)
          edition.update_column(:lookup_requested_at, 38.hours.ago)
          ::Books::Goodreads::FetchPageJob.expects(:request).never

          RecoverImports.call
        end
      end
    end
  end
end
