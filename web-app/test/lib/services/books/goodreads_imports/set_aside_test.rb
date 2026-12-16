# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module GoodreadsImports
      class SetAsideTest < ActiveSupport::TestCase
        include GoodreadsImportHelper

        DETAIL = "could not be checked with Goodreads"

        setup do
          freeze_time
          stub_resolution_services
          @import = ::Books::GoodreadsImport.create!(user: users(:editor_user), status: :verifying)
          @other = ::Books::GoodreadsImport.create!(user: users(:regular_user), status: :verifying)
        end

        def waiting(import, **attributes)
          edition = goodreads_edition(**attributes)
          decision = ::MatchDecision.create!(finder: "DataImporters::Books::Book::Finder", subject: edition, outcome: :unmatched,
            confidence: :high, decided_by: :rule, needs_review: true)
          edition.update!(verification: :pending, match_decision: decision, pending_import: import)
          [edition, import.rows.create!(row_number: import.rows.count + 1, goodreads_edition: edition)]
        end

        def share(edition, import)
          import.rows.create!(row_number: import.rows.count + 1, goodreads_edition: edition)
        end

        def set_aside(*rows)
          SetAside.call(rows: ::Books::GoodreadsImportRow.where(id: rows.map(&:id)), detail: DETAIL)
        end

        test "the rows become unchecked with the detail, and an edition nobody else waits on is released" do
          edition, row = waiting(@import)
          edition.update!(lookup_requested_at: Time.current, lookup_after: 1.day.from_now)

          assert set_aside(row).success?

          edition.reload
          assert_equal ["unchecked", DETAIL], row.reload.slice(:outcome, :outcome_detail).values
          assert_equal [true, nil, nil, nil], [edition.verification_not_needed?, edition.pending_import_id, edition.lookup_requested_at, edition.lookup_after]
          assert_not edition.match_decision.needs_review
        end

        test "an edition another in-progress import still has pending rows on goes to that import" do
          edition, row = waiting(@import)
          share(edition, @other)

          set_aside(row)

          edition.reload
          assert_equal [true, @other.id], [edition.verification_pending?, edition.pending_import_id]
          assert edition.match_decision.needs_review
        end

        test "an edition stays with its owner while that import still has a pending row on it, whichever import is older" do
          edition, row = waiting(@other)
          share(edition, @import)
          third = ::Books::GoodreadsImport.create!(user: users(:admin_user), status: :verifying)
          setting_aside = share(edition, third)

          set_aside(setting_aside)

          assert_equal [@other.id, "unchecked"], [edition.reload.pending_import_id, setting_aside.reload.outcome]
          assert_equal "pending", row.reload.outcome
        end

        test "a legacy replay import is never handed the edition, and the edition is released" do
          edition, row = waiting(@import)
          replay = ::Books::GoodreadsImport.create!(user: users(:admin_user), status: :resolving, source: :legacy_replay,
            legacy_import_id: 999_104)
          share(edition, replay)

          set_aside(row)

          assert_equal [true, nil], [edition.reload.verification_not_needed?, edition.pending_import_id]
        end

        test "the rows and the editions change together, so a failure leaves nothing half done" do
          edition, row = waiting(@import)
          # The release writes the edition first and its decision last, so this fails after the edition changed.
          ::MatchDecision.stubs(:where).raises(RuntimeError, "boom")

          assert_raises(RuntimeError) { set_aside(row) }

          assert_equal ["pending", true], [row.reload.outcome, edition.reload.verification_pending?]
        end

        def count_queries
          count = 0
          counter = ->(*, payload) { count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:cached] }
          ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
          count
        end

        # Giving up on a 10,000-book import ran in a web request (a rejection).
        test "the number of queries does not grow with the number of editions, released or handed over" do
          small = Array.new(2) { waiting(@import) }
          large = Array.new(12) { waiting(@import) }
          small.last(1).each { |edition, _| share(edition, @other) }
          large.last(6).each { |edition, _| share(edition, @other) }
          small_rows = small.map(&:last)
          large_rows = large.map(&:last)

          few = count_queries { set_aside(*small_rows) }
          many = count_queries { set_aside(*large_rows) }

          assert_equal few, many
          assert_equal [1, 6], [small.count { |edition, _| edition.reload.pending_import_id == @other.id }, large.count { |edition, _| edition.reload.pending_import_id == @other.id }]
          assert_equal [1, 6], [small.count { |edition, _| edition.verification_pending? }, large.count { |edition, _| edition.verification_pending? }]
          assert_equal [1, 6], [small.count { |edition, _| edition.match_decision.reload.needs_review }, large.count { |edition, _| edition.match_decision.reload.needs_review }]
        end

        test "an import that is finished, rejected or has no pending row on the edition is not handed it" do
          edition, row = waiting(@import)
          finished = ::Books::GoodreadsImport.create!(user: users(:admin_user), status: :complete)
          share(edition, finished)
          rejected = ::Books::GoodreadsImport.create!(user: users(:contractor_user), status: :verifying, review_status: :rejected)
          share(edition, rejected)
          settled = ::Books::GoodreadsImport.create!(user: users(:google_user), status: :verifying)
          share(edition, settled).update!(outcome: :skipped)

          set_aside(row)

          assert_equal [true, nil], [edition.reload.verification_not_needed?, edition.pending_import_id]
        end

        test "a row whose edition already has a book stays pending, and the edition is left exactly as it is" do
          book = ::Books::Book.create!(title: "The Quiet Year", provisional: true)
          edition = goodreads_edition(book: book, resolution: :created, verification: :unverified, resolved_at: 1.day.ago)
          row = @import.rows.create!(row_number: 1, goodreads_edition: edition)

          assert_no_changes -> { edition.reload.attributes } do
            set_aside(row)
          end
          assert_equal "pending", row.reload.outcome
        end

        test "an unresolved edition that is not waiting has its rows set aside" do
          edition = goodreads_edition(title: "Broken")
          row = @import.rows.create!(row_number: 1, goodreads_edition: edition)

          assert_no_changes -> { edition.reload.attributes } do
            set_aside(row)
          end
          assert_equal ["unchecked", DETAIL], row.reload.slice(:outcome, :outcome_detail).values
        end

        # A change committed after the caller chose its rows and before the
        # editions are locked.
        def after_rows_read(&change)
          fired = false
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
            next if fired || !payload[:sql].include?('FROM "books_goodreads_import_rows"')

            fired = true
            change.call
          end
          yield
          assert fired
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber)
        end

        test "an edition settled after the rows were read keeps its book, and the reader keeps the row" do
          edition, row = waiting(@import)
          book = ::Books::Book.create!(title: "The Quiet Year", provisional: false)

          after_rows_read do
            ::Books::GoodreadsEdition.where(id: edition.id).update_all(book_id: book.id, resolution: ::Books::GoodreadsEdition.resolutions[:created],
              verification: ::Books::GoodreadsEdition.verifications[:verified], resolved_at: Time.current, pending_import_id: nil)
            set_aside(row)
          end

          assert_equal ["pending", book.id], [row.reload.outcome, edition.reload.book_id]
        end

        test "an edition parked after the rows were read keeps its rows pending for the parking" do
          edition, row = waiting(@import)

          after_rows_read do
            ::Books::GoodreadsEdition.where(id: edition.id).update_all(resolution: ::Books::GoodreadsEdition.resolutions[:parked],
              verification: ::Books::GoodreadsEdition.verifications[:not_found], resolved_at: Time.current, pending_import_id: nil)
            set_aside(row)
          end

          assert_equal ["pending", true], [row.reload.outcome, edition.reload.parked?]
        end

        test "rows that were not handed over are not touched" do
          edition, row = waiting(@import)
          other_row = share(edition, @other)

          set_aside(row)

          assert_equal "pending", other_row.reload.outcome
        end

        test "a row that is no longer pending is not set aside again" do
          _, row = waiting(@import)
          row.update!(outcome: :skipped, outcome_detail: "already on your lists")

          set_aside(row)

          assert_equal ["skipped", "already on your lists"], row.reload.slice(:outcome, :outcome_detail).values
        end
      end
    end
  end
end
