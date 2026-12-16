# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module GoodreadsImports
      class StopLookupsTest < ActiveSupport::TestCase
        include GoodreadsImportHelper

        DETAIL = "lookups stopped: too few of this file's books are on Goodreads"

        setup do
          freeze_time
          stub_resolution_services
          @import = ::Books::GoodreadsImport.create!(user: users(:editor_user), status: :verifying)
          @book = books_books(:war_and_peace)
        end

        def row_on(edition, import = @import)
          import.rows.create!(row_number: import.rows.count + 1, goodreads_edition: edition)
        end

        def parked(count, import: @import)
          Array.new(count) do
            row_on(goodreads_edition(title: "Parked #{import.rows.count}", resolution: :parked, verification: :not_found, resolved_at: Time.current), import)
          end
        end

        def verified(count, import: @import)
          Array.new(count) do
            row_on(goodreads_edition(title: "Verified #{import.rows.count}", book: @book, resolution: :created, verification: :verified,
              resolved_at: Time.current), import)
          end
        end

        def matched(count, import: @import)
          Array.new(count) do
            row_on(goodreads_edition(title: "Matched #{import.rows.count}", book: @book, resolution: :matched, verification: :not_needed,
              resolved_at: Time.current), import)
          end
        end

        def waiting(import: @import)
          edition = goodreads_edition(title: "Waiting #{import.rows.count}")
          decision = ::MatchDecision.create!(finder: "DataImporters::Books::Book::Finder", subject: edition, outcome: :unmatched,
            confidence: :high, decided_by: :rule, needs_review: true)
          edition.update!(verification: :pending, match_decision: decision, pending_import: import)
          [edition, row_on(edition, import)]
        end

        def stop(import = @import)
          StopLookups.call(import: import)
        end

        test "19 misses of 25 answers do not stop the import" do
          parked(19)
          verified(6)

          assert_not stop.data[:stopped]
          assert @import.reload.lookups_open?
        end

        test "20 misses of 25 answers stop it" do
          parked(20)
          verified(5)

          assert stop.data[:stopped]
          assert @import.reload.lookups_stopped?
        end

        test "24 answers are too few however many are misses; 25 are enough" do
          parked(24)
          assert_not stop.data[:stopped]

          parked(1)
          assert stop.data[:stopped]
        end

        test "a real library with a few dead pages is not stopped" do
          parked(25)
          matched(26)

          assert_not stop.data[:stopped]
          assert @import.reload.lookups_open?
        end

        test "misses equal to matches do not stop it; one more does" do
          parked(25)
          matched(25)
          assert_not stop.data[:stopped]

          parked(1)
          assert stop.data[:stopped]
        end

        test "real books first do not get a joke file through" do
          verified(25)
          parked(98)
          assert_not stop.data[:stopped]

          parked(1)
          assert_not stop.data[:stopped]

          parked(1)
          assert stop.data[:stopped]
        end

        def untried(count, import: @import)
          Array.new(count) do
            row_on(goodreads_edition(title: "Untried #{import.rows.count}"), import)
          end
        end

        # Answers the finder with a match for the "Real" titles and nothing for
        # the rest, so ResolveImport runs for real.
        class FakeFinder
          def initialize(book)
            @book = book
          end

          def call(query:, subject:)
            decision = ::MatchDecision.create!(finder: "DataImporters::Books::Book::Finder", subject: subject,
              outcome: subject.title.start_with?("Real") ? :matched : :unmatched, confidence: :high, decided_by: :rule)
            matched = subject.title.start_with?("Real")
            ::DataImporters::Match.new(outcome: matched ? :matched : :unmatched, record: matched ? @book : nil, confidence: :high,
              decided_by: :rule, reason: "test", candidates: [], decision: decision)
          end
        end

        test "dead pages early in a file do not stop a real library whose matches come after" do
          rows = Array.new(30) { |index| {"Book Id" => (95_000_000 + index).to_s, "Title" => "Dead #{index}", "Author" => "Anna Brenner"} } +
            Array.new(200) { |index| {"Book Id" => (95_100_000 + index).to_s, "Title" => "Real #{index}", "Author" => "Leo Tolstoy"} } +
            [{"Book Id" => "95200000", "Title" => "Unknown", "Author" => "Nobody Known"}]
          30.times { |index| goodreads_page(goodreads_book_id: 95_000_000 + index, outcome: :not_found) }
          @import.update!(status: :resolving)
          ParseRows.call(import: @import, rows: goodreads_rows(*rows))

          ResolveImport.call(import: @import, finder: FakeFinder.new(@book))

          assert @import.reload.lookups_open?
          assert_equal [30, 200], [@import.parked_count, @import.matched_count]
          assert_empty @import.rows.unchecked
        end

        test "a file of more than 200 books is judged once 200 are tried, and not at 199" do
          parked(198)
          verified(1)
          untried(50)
          assert_not stop.data[:stopped]

          verified(1)
          assert stop.data[:stopped]
        end

        test "a file smaller than 200 is judged only once all of it is tried" do
          parked(25)
          late = untried(1)
          assert_not stop.data[:stopped]

          late.first.goodreads_edition.update!(resolution: :parked, verification: :not_found, resolved_at: Time.current)
          assert stop.data[:stopped]
        end

        test "an edition is counted once however many rows name it" do
          edition = goodreads_edition(resolution: :parked, verification: :not_found, resolved_at: Time.current)
          25.times { row_on(edition) }

          assert_not stop.data[:stopped]
        end

        test "stopping sets aside what waits, keeps what matched, and asks for nothing more" do
          parked(25)
          matches = matched(1)
          edition, row = waiting
          edition.update!(lookup_requested_at: Time.current)

          assert stop.data[:stopped]

          assert_equal ["unchecked", DETAIL], row.reload.slice(:outcome, :outcome_detail).values
          assert_equal "pending", matches.first.reload.outcome
          assert edition.reload.verification_not_needed?
          assert_empty @import.rows.awaiting_goodreads

          # Whatever starts waiting afterwards is set aside on the next call.
          later, later_row = waiting
          assert stop.data[:stopped]
          assert_equal ["unchecked", true], [later_row.reload.outcome, later.reload.verification_not_needed?]
          ::Books::Goodreads::FetchPageJob.expects(:request).never
          assert_empty RequestLookups.call(import: @import).data[:requested]
        end

        test "an edition shared with another reader's running import goes to that import" do
          parked(25)
          edition, row = waiting
          other = ::Books::GoodreadsImport.create!(user: users(:regular_user), status: :verifying)
          row_on(edition, other)

          stop

          assert_equal "unchecked", row.reload.outcome
          assert_equal [true, other.id], [edition.reload.verification_pending?, edition.pending_import_id]
        end

        test "an edition is never handed to an import that has stopped" do
          parked(25)
          edition, = waiting
          other = ::Books::GoodreadsImport.create!(user: users(:regular_user), status: :verifying, lookups: :stopped)
          other_row = row_on(edition, other)

          stop

          assert_equal [true, nil], [edition.reload.verification_not_needed?, edition.pending_import_id]
          assert_equal "pending", other_row.reload.outcome
        end

        test "a forced import is never stopped" do
          parked(25)
          @import.update!(lookups: :forced)

          assert_not stop.data[:stopped]
          assert @import.reload.lookups_forced?
        end

        test "an import that is not in progress, or was rejected, is left alone" do
          parked(25)
          _, row = waiting
          @import.update!(status: :complete)
          assert_not stop.data[:stopped]

          @import.update!(status: :verifying, review_status: :rejected)
          assert_not stop.data[:stopped]

          assert_equal ["open", "pending"], [@import.reload.lookups, row.reload.outcome]
        end

        test "it reads the import fresh, so a copy loaded before the import finished stops nothing" do
          parked(25)
          stale = ::Books::GoodreadsImport.find(@import.id)
          ::Books::GoodreadsImport.where(id: @import.id).update_all(status: ::Books::GoodreadsImport.statuses[:complete])

          assert_not stop(stale).data[:stopped]
          assert @import.reload.lookups_open?
        end

        test "an import being stopped twice at once is stopped once" do
          parked(25)
          _, row = waiting
          stale = ::Books::GoodreadsImport.find(@import.id)

          assert stop.data[:stopped]
          assert stop(stale).data[:stopped]
          assert_equal "unchecked", row.reload.outcome
        end

        test "a dry run is never stopped" do
          parked(25)
          ::Books::GoodreadsImport.where(id: @import.id).update_all(status: ::Books::GoodreadsImport.statuses[:complete])

          assert_not stop.data[:stopped]
        end

        test "an edition only a set-aside row names is not untried, so it does not switch the rule off" do
          parked(20)
          verified(4)
          row = row_on(goodreads_edition(title: "Given Up"))
          row.update!(outcome: :unchecked)
          # 26 editions; the rule judges once 26 are tried or none is untried.
          Rails.application.config.x.goodreads_imports.stubs(:stop_after_tried).returns(26)
          verified(1)

          assert stop.data[:stopped]
        end

        test "an edition a pending row still names is untried" do
          parked(20)
          verified(4)
          row_on(goodreads_edition(title: "Not Yet Tried"))
          Rails.application.config.x.goodreads_imports.stubs(:stop_after_tried).returns(26)
          verified(1)

          assert_not stop.data[:stopped]
        end

        test "an import that is queued or parsing is not judged" do
          parked(20)
          verified(5)

          %i[queued parsing].each do |status|
            @import.update_columns(status: ::Books::GoodreadsImport.statuses[status])
            assert_not stop.data[:stopped], status.to_s
            assert @import.reload.lookups_open?
          end
        end
      end
    end
  end
end
