# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module GoodreadsImports
      class NoUsableAnswerTest < ActiveSupport::TestCase
        include GoodreadsImportHelper

        setup do
          freeze_time
          stub_resolution_services
          @import = ::Books::GoodreadsImport.create!(user: users(:editor_user), status: :verifying)
          @other_import = ::Books::GoodreadsImport.create!(user: users(:regular_user), status: :verifying)
        end

        # An edition waiting for its page, in the lookup line, with one row.
        def waiting(import, **attributes)
          edition = goodreads_edition(**attributes)
          decision = ::MatchDecision.create!(finder: "DataImporters::Books::Book::Finder", subject: edition, outcome: :unmatched,
            confidence: :high, decided_by: :rule, needs_review: true)
          edition.update!(verification: :pending, match_decision: decision, pending_import: import, lookup_requested_at: Time.current)
          [edition, import.rows.create!(row_number: import.rows.count + 1, goodreads_edition: edition)]
        end

        # What RequestLookups does a day later.
        def ask_again(edition)
          edition.update_columns(lookup_requested_at: Time.current, lookup_after: nil)
        end

        def editions(edition) = ::Books::GoodreadsEdition.where(id: edition.id)

        test "a day with no answer counts against the row, takes the edition out of the line and makes it wait a day" do
          edition, row = waiting(@import)

          NoUsableAnswer.call(editions: editions(edition))

          edition.reload
          assert_equal [1, "pending"], [row.reload.lookup_failures, row.outcome]
          assert_nil edition.lookup_requested_at
          assert_equal 24.hours.from_now, edition.lookup_after
          assert edition.verification_pending?
        end

        test "with no wait the edition leaves the line at once and may be asked for again" do
          edition, row = waiting(@import)

          NoUsableAnswer.call(editions: editions(edition), retry_after: 0.seconds)

          edition.reload
          assert_equal [1, nil, nil], [row.reload.lookup_failures, edition.lookup_requested_at, edition.lookup_after]
        end

        test "the third failed day sets the row aside and lets the edition go" do
          edition, row = waiting(@import)
          3.times do
            ask_again(edition)
            NoUsableAnswer.call(editions: editions(edition))
          end

          assert_equal ["unchecked", "could not be checked with Goodreads"], row.reload.slice(:outcome, :outcome_detail).values
          assert_equal [true, nil, nil], [edition.reload.verification_not_needed?, edition.resolved_at, edition.pending_import_id]
          assert_nil edition.lookup_after
          assert_not edition.match_decision.needs_review
        end

        test "another reader who has waited less keeps waiting, and owns the book that comes" do
          edition, first = waiting(@import)
          2.times do
            ask_again(edition)
            NoUsableAnswer.call(editions: editions(edition))
          end
          second = @other_import.rows.create!(row_number: 1, goodreads_edition: edition)
          ask_again(edition)
          NoUsableAnswer.call(editions: editions(edition))

          assert_equal %w[unchecked pending], [first.reload.outcome, second.reload.outcome]
          assert_equal [true, @other_import.id], [edition.reload.verification_pending?, edition.pending_import_id]
          assert_equal 24.hours.from_now, edition.lookup_after
        end

        test "an edition not in the line is not counted, so two jobs for one id on one day count once" do
          edition, row = waiting(@import)

          NoUsableAnswer.call(editions: editions(edition))
          later = 3.hours.from_now
          travel_to(later) { NoUsableAnswer.call(editions: editions(edition)) }

          assert_equal 1, row.reload.lookup_failures
          assert_equal 24.hours.since(Time.current), edition.reload.lookup_after
        end

        test "every edition of the id in the line counts once for its own rows" do
          first, first_row = waiting(@import)
          second, second_row = waiting(@import, goodreads_book_id: first.goodreads_book_id, title: "Sibling", signature: "sibling|anna brenner")

          NoUsableAnswer.call(editions: ::Books::GoodreadsEdition.where(goodreads_book_id: first.goodreads_book_id))

          assert_equal [1, 1], [first_row.reload.lookup_failures, second_row.reload.lookup_failures]
          assert_equal [nil, nil], [first.reload.lookup_requested_at, second.reload.lookup_requested_at]
        end

        test "only pending rows are counted" do
          edition, row = waiting(@import)
          done = @other_import.rows.create!(row_number: 1, goodreads_edition: edition, outcome: :unchecked)

          NoUsableAnswer.call(editions: editions(edition))

          assert_equal [1, 0], [row.reload.lookup_failures, done.reload.lookup_failures]
        end

        test "a legacy replay import's row on the edition is neither counted nor given up on" do
          edition, row = waiting(@import)
          replay = ::Books::GoodreadsImport.create!(user: users(:admin_user), status: :resolving, source: :legacy_replay,
            legacy_import_id: 999_101)
          replay_row = replay.rows.create!(row_number: 1, goodreads_edition: edition, lookup_failures: 2)

          NoUsableAnswer.call(editions: editions(edition))

          assert_equal [1, 2, "pending"], [row.reload.lookup_failures, replay_row.reload.lookup_failures, replay_row.outcome]
        end

        test "a book created unverified earlier is left exactly as it is" do
          book = ::Books::Book.create!(title: "The Quiet Year", provisional: true)
          edition = goodreads_edition(book: book, resolution: :created, verification: :unverified, resolved_at: 1.day.ago,
            lookup_requested_at: Time.current)
          row = @import.rows.create!(row_number: 1, goodreads_edition: edition)

          assert_no_changes -> { [edition.reload.attributes, row.reload.attributes] } do
            NoUsableAnswer.call(editions: editions(edition))
          end
        end

        test "the counts and the set-aside are one transaction, so a retry cannot count twice" do
          edition, row = waiting(@import)
          row.update!(lookup_failures: 2)
          SetAside.stubs(:call).raises(RuntimeError, "boom")

          assert_raises(RuntimeError) { NoUsableAnswer.call(editions: editions(edition)) }

          assert_equal [2, "pending"], [row.reload.lookup_failures, row.outcome]
          assert_not_nil edition.reload.lookup_requested_at
        end

        test "editions are locked in id order before anything is decided" do
          first, = waiting(@import)
          second, = waiting(@import)
          statements = []
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] }

          NoUsableAnswer.call(editions: ::Books::GoodreadsEdition.where(id: [second.id, first.id]))

          ActiveSupport::Notifications.unsubscribe(subscriber)
          lock = statements.find { |sql| sql.include?("FOR UPDATE") && sql.include?("books_goodreads_editions") }
          assert_match(/ORDER BY "books_goodreads_editions"."id" ASC/, lock)
        end
      end
    end
  end
end
