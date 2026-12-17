# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module GoodreadsImports
      # An export of invented books with valid ISBNs, run through the real
      # RunImport, FetchPageJob, SettleEditionsJob and StopLookups. Only the
      # HTTP fetch (FetchPage) and outside services are stubbed. Whatever
      # Goodreads says, nothing is created; and every case must still finish,
      # having really asked Goodreads, so none passes by doing nothing.
      class JokeFileTest < ActiveSupport::TestCase
        include GoodreadsImportHelper

        FETCH = Services::Books::GoodreadsPages::FetchPage
        ROWS = 30
        FIRST_ID = 91_000_000
        # A 30-book file is smaller than stop_after_tried, so it is judged only
        # once every book is tried (resolved, or waiting on Goodreads). When
        # each lookup is answered as the run resolves the file, the 30th is
        # resolved but not yet asked for when the 29th answer arrives; when the
        # whole file already waits (a block, the day's cap), 25 answers do it.
        ASKED_AS_RESOLVED = ROWS - 1
        ASKED_ALL_WAITING = 25

        setup do
          freeze_time
          stub_resolution_services
          # The jobs run for real (Sidekiq is inline); the gate has no spacing,
          # so a frozen clock never leaves a job waiting for its turn.
          ::Books::Goodreads::FetchPageJob.unstub(:perform_async)
          @gate = stub_fetch_gate(fetch_interval: 0)
          ::Books::ReadingGoals::PurgeCachedPagesJob.stubs(:perform_async)
          ::Books::PurgeShowPagesJob.stubs(:perform_async)
          @user = User.create!(email: "joke@example.com", role: :user, email_verified: false)
          @fetched = []
        end

        def isbn13(number)
          digits = "978#{number.to_s.rjust(9, "0")}".chars.map(&:to_i)
          check = (10 - digits.each_with_index.sum { |digit, index| digit * (index.even? ? 1 : 3) } % 10) % 10
          "978#{number.to_s.rjust(9, "0")}#{check}"
        end

        def word(number)
          number.to_s(26).tr("0-9a-p", "a-z")
        end

        def joke_row(index)
          {"Book Id" => (FIRST_ID + index).to_s, "Title" => "The #{word(index + 700)} of #{word(index + 1400)}",
           "Author" => "#{word(index + 2100).capitalize} #{word(index + 2800).capitalize}", "ISBN13" => "=\"#{isbn13(index + 100_000)}\"",
           "Exclusive Shelf" => "read"}
        end

        def upload
          @user.goodreads_imports.create!(status: :queued).tap do |import|
            import.file.attach(io: StringIO.new(goodreads_csv(*Array.new(ROWS) { |index| joke_row(index) })), filename: "export.csv",
              content_type: "text/csv", identify: false)
          end
        end

        def run_import(import)
          ::Books::Goodreads::RunImportJob.new.perform(import.id)
          import.reload
        end

        # Goodreads' answer to every fetch from now on. :found confirms the
        # given row indexes and says "not found" to the rest.
        def goodreads_says(outcome, confirmed: [])
          FETCH.unstub(:call)
          # Either kind of stored page is a :found or :not_found answer to the job.
          answer = (outcome == :other_book) ? :found : outcome
          FETCH.stubs(:call).with { |goodreads_book_id:, **| record_fetch(goodreads_book_id, outcome, confirmed) }
            .returns(FETCH::Result.new(success?: true, data: {outcome: answer, page: nil}, errors: []))
        end

        def record_fetch(goodreads_book_id, outcome, confirmed)
          @fetched << goodreads_book_id
          # FetchPage replaces a page copied from the old site with Goodreads' answer.
          ::Books::GoodreadsPage.legacy.where(goodreads_book_id: goodreads_book_id).delete_all
          return true if ::Books::GoodreadsPage.exists?(goodreads_book_id: goodreads_book_id)

          index = goodreads_book_id - FIRST_ID
          case outcome
          when :not_found then goodreads_page(goodreads_book_id: goodreads_book_id, outcome: :not_found)
          when :other_book
            goodreads_page(goodreads_book_id: goodreads_book_id, title: "A Wholly Different Story", authors: [["Someone Else Entirely", "Author"]])
          when :found
            row = joke_row(index)
            if confirmed.include?(index)
              goodreads_page(goodreads_book_id: goodreads_book_id, title: row["Title"], authors: [[row["Author"], "Author"]])
            else
              goodreads_page(goodreads_book_id: goodreads_book_id, outcome: :not_found)
            end
          end
          true
        end

        def catalogue
          [::Books::Book.count, ::Books::Author.count, ::Identifier.count, WorkflowRun.count]
        end

        def sweep
          RecoverImports.call
        end

        def next_day
          travel_to(Time.current.utc.tomorrow.beginning_of_day + 1.hour)
        end

        def assert_nothing_created(import)
          assert_equal @before, catalogue
          assert_equal [], import.records.to_a
          assert import.rows.none?(&:applied?)
        end

        def assert_finished_without_looking_up_everything(import, asked: ASKED_AS_RESOLVED)
          assert import.complete?, "import is #{import.status}"
          assert_not_nil import.finished_at
          assert import.lookups_stopped?
          assert_equal asked, @fetched.size, "Goodreads was asked for #{@fetched.size} of #{ROWS} books"
          assert_equal [asked, ROWS - asked], [import.rows.parked.count, import.rows.unchecked.count]
          assert_empty import.rows.awaiting_goodreads
        end

        # Three real books (cached, matched) first in the file, then the invented
        # ones, each on a shelf of its own.
        def upload_with_real_books
          real = [books_books(:war_and_peace), books_books(:crime_and_punishment), books_books(:got)].map do |book|
            title = "Real Book #{book.id}"
            goodreads_edition(title: title, primary_author: "Real Author", goodreads_book_id: 77_000_000 + book.id,
              book: book, resolution: :matched, resolved_at: Time.current)
            {"Book Id" => (77_000_000 + book.id).to_s, "Title" => title, "Author" => "Real Author", "Exclusive Shelf" => "read",
             "Bookshelves" => "classics"}
          end
          jokes = Array.new(ROWS) { |index| joke_row(index).merge("Bookshelves" => "jokes") }
          @user.goodreads_imports.create!(status: :queued).tap do |import|
            import.file.attach(io: StringIO.new(goodreads_csv(*real, *jokes)), filename: "export.csv",
              content_type: "text/csv", identify: false)
          end
        end

        def titles_on(name)
          ::Books::UserList.where(user: @user, name: name).flat_map { |list| list.user_list_items.map { |item| item.listable.title } }.sort
        end

        test "real books in a file of invented ones are on the lists before the first lookup, and nothing is created for the rest" do
          real = ["A Game of Thrones", "Crime and Punishment", "War and Peace"]
          at_first_fetch = nil
          FETCH.stubs(:call).with do |goodreads_book_id:, **|
            at_first_fetch ||= [titles_on("Books I've Read"), titles_on("classics")]
            record_fetch(goodreads_book_id, :not_found, [])
          end.returns(FETCH::Result.new(success?: true, data: {outcome: :not_found, page: nil}, errors: []))
          import = upload_with_real_books
          @before = catalogue

          run_import(import)

          assert_equal [real, real], at_first_fetch
          assert import.complete?
          assert import.lookups_stopped?
          assert_equal @before, catalogue
          assert_equal [], import.records.to_a
          assert_equal [real, real], [titles_on("Books I've Read"), titles_on("classics")]
          assert_empty ::Books::UserList.custom.where(user: @user, name: "jokes")
          assert_equal 3, import.rows.applied.count
        end

        test "when every page is not found, the import stops before every book is looked up and creates nothing" do
          goodreads_says(:not_found)
          import = upload
          @before = catalogue

          run_import(import)

          assert_finished_without_looking_up_everything(import)
          assert_nothing_created(import)
        end

        # The old site's scraper added an export row's own author to the names it
        # kept, so a page copied from it can repeat an invented one.
        test "when pages copied from the old site name the same invented books, Goodreads is still asked and nothing is created" do
          ROWS.times do |index|
            row = joke_row(index)
            goodreads_page(goodreads_book_id: FIRST_ID + index, source: :legacy, title: row["Title"], authors: [[row["Author"], nil]])
          end
          goodreads_says(:not_found)
          import = upload
          @before = catalogue

          run_import(import)

          assert_finished_without_looking_up_everything(import)
          assert_nothing_created(import)
        end

        test "when every page is about another book, the import stops asking and creates nothing" do
          goodreads_says(:other_book)
          import = upload
          @before = catalogue

          run_import(import)

          assert_finished_without_looking_up_everything(import)
          assert_nothing_created(import)
        end

        test "when Goodreads blocks us, the import waits, and once it answers it stops and creates nothing" do
          goodreads_says(:blocked)
          import = upload
          @before = catalogue

          run_import(import)

          assert_equal ["verifying", 1], [import.status, @fetched.size]
          assert_equal 30, import.rows.awaiting_goodreads.count

          travel 7.hours
          goodreads_says(:not_found)
          sweep

          import.reload
          assert_equal 1 + ASKED_ALL_WAITING, @fetched.size
          assert import.complete?
          assert import.lookups_stopped?
          assert_nothing_created(import)
        end

        test "when the day's cap is spent, the import waits for each day, and stops once it has judged the file" do
          @gate = stub_fetch_gate(fetch_interval: 0, daily_fetch_cap: 10)
          goodreads_says(:not_found)
          import = upload
          @before = catalogue

          run_import(import)
          assert_equal ["verifying", 10], [import.status, @fetched.size]

          2.times do
            next_day
            sweep
          end

          assert_finished_without_looking_up_everything(import.reload, asked: ASKED_ALL_WAITING)
          assert_nothing_created(import)
        end

        test "when no usable answer comes on 3 days, every row is given up and the import finishes with nothing created" do
          goodreads_says(:unparseable)
          import = upload
          @before = catalogue

          run_import(import)
          assert_equal ["verifying", ROWS], [import.status, @fetched.size]

          2.times do
            travel 25.hours
            sweep
          end

          import.reload
          assert import.complete?
          assert import.lookups_open?
          assert_equal ROWS * 3, @fetched.size
          assert_equal [ROWS], [import.rows.unchecked.count]
          assert_nothing_created(import)
        end

        test "the same file uploaded again costs no lookups: its books are already parked" do
          goodreads_says(:not_found)
          run_import(upload)
          asked = @fetched.size
          @before = catalogue

          again = run_import(upload)

          assert_equal asked, @fetched.size
          assert again.complete?
          assert again.lookups_stopped?
          assert_equal [ASKED_AS_RESOLVED, 1], [again.rows.parked.count, again.rows.unchecked.count]
          assert_equal @before, catalogue
        end

        test "rerunning a stopped import as forced looks up what was set aside, and approves the books Goodreads confirmed" do
          confirmed = (25...ROWS).to_a
          goodreads_says(:found, confirmed: confirmed)
          import = upload
          run_import(import)
          assert import.lookups_stopped?
          assert_equal ASKED_AS_RESOLVED, @fetched.size
          first_finished_at = import.finished_at
          # The confirmed books asked for before the stop were made and approved;
          # the one set aside was not looked up.
          assert_equal [4, 1], [import.created_count, import.rows.unchecked.count]

          travel 1.hour
          assert Rerun.call(import: import).success?

          import.reload
          assert_equal ROWS, @fetched.size
          assert import.complete?
          assert import.lookups_forced?
          assert import.finished_at > first_finished_at
          assert import.review_approved?
          assert_equal [5, 25, 0], [import.created_count, import.parked_count, import.rows.unchecked.count]
          books = ::Books::Book.where(title: confirmed.map { |index| joke_row(index)["Title"] })
          assert_equal 5, books.count
          assert books.none?(&:provisional?)
        end
      end
    end
  end
end
