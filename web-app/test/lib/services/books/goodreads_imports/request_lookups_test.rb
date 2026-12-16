# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module GoodreadsImports
      class RequestLookupsTest < ActiveSupport::TestCase
        include GoodreadsImportHelper

        # Sidekiq runs inline in tests: the request itself is stubbed, and the
        # gate runs on FakeRedis.
        setup do
          freeze_time
          @gate = stub_fetch_gate
          ::Books::Goodreads::FetchPageJob.stubs(:request)
          @import = ::Books::GoodreadsImport.create!(user: users(:editor_user), status: :verifying)
        end

        def waiting_editions(count, import: @import, **attributes)
          Array.new(count) do |index|
            edition = goodreads_edition(title: "Waiting #{import.rows.count}.#{index}", **attributes)
            edition.update!(verification: :pending, pending_import: import)
            import.rows.create!(row_number: import.rows.count + 1, goodreads_edition: edition)
            edition
          end
        end

        test "asks for 50 at most, and for more as those are answered" do
          editions = waiting_editions(60)
          ::Books::Goodreads::FetchPageJob.expects(:request).with(editions.first(50).map(&:goodreads_book_id))

          assert_equal 50, RequestLookups.call(import: @import).data[:requested].size
          assert_empty RequestLookups.call(import: @import).data[:requested]

          editions.first(10).each { |edition| edition.update!(verification: :verified) }
          ::Books::Goodreads::FetchPageJob.expects(:request).with(editions.last(10).map(&:goodreads_book_id))

          assert_equal editions.last(10).map(&:goodreads_book_id), RequestLookups.call(import: @import).data[:requested]
        end

        test "marks the editions it asked for and leaves the rest unasked" do
          editions = waiting_editions(52)

          RequestLookups.call(import: @import)

          assert_equal [50, 2], [editions.count { |e| e.reload.lookup_requested_at == Time.current },
            editions.count { |e| e.lookup_requested_at.nil? }]
        end

        test "two editions of one Goodreads id are one lookup" do
          first = goodreads_edition
          second = goodreads_edition(goodreads_book_id: first.goodreads_book_id, title: "Another", signature: "another|anna brenner")
          [first, second].each do |edition|
            edition.update!(verification: :pending, pending_import: @import)
            @import.rows.create!(row_number: @import.rows.count + 1, goodreads_edition: edition)
          end
          ::Books::Goodreads::FetchPageJob.expects(:request).with([first.goodreads_book_id])

          assert_equal [first.goodreads_book_id], RequestLookups.call(import: @import).data[:requested]
          assert_equal [Time.current, Time.current], [first.reload.lookup_requested_at, second.reload.lookup_requested_at]
        end

        test "an id another import already asked for is counted, not asked for again" do
          other = ::Books::GoodreadsImport.create!(user: users(:regular_user), status: :verifying)
          shared = waiting_editions(1).first
          other.rows.create!(row_number: 1, goodreads_edition: shared)
          RequestLookups.call(import: other)
          own = waiting_editions(50)
          ::Books::Goodreads::FetchPageJob.expects(:request).with(own.first(49).map(&:goodreads_book_id))

          requested = RequestLookups.call(import: @import).data[:requested]

          assert_equal own.first(49).map(&:goodreads_book_id), requested
          assert_not_includes requested, shared.goodreads_book_id
        end

        test "asks for nothing while Goodreads blocks us or the day is spent" do
          editions = waiting_editions(2)
          ::Books::Goodreads::FetchPageJob.expects(:request).never

          @gate.block!
          assert_empty RequestLookups.call(import: @import).data[:requested]

          spent = stub_fetch_gate(daily_fetch_cap: 1)
          spent.reserve
          assert_empty RequestLookups.call(import: @import).data[:requested]
          assert_equal [nil, nil], editions.map { |edition| edition.reload.lookup_requested_at }
        end

        test "an edition told to wait is asked for only once its time has come" do
          edition = waiting_editions(1).first
          edition.update!(lookup_after: 1.hour.from_now)

          assert_empty RequestLookups.call(import: @import).data[:requested]
          assert_nil edition.reload.lookup_requested_at

          travel 61.minutes

          assert_equal [edition.goodreads_book_id], RequestLookups.call(import: @import).data[:requested]
          assert_nil edition.reload.lookup_after
        end

        test "a finished, rejected or stopped import asks for nothing" do
          editions = waiting_editions(1)
          ::Books::Goodreads::FetchPageJob.expects(:request).never

          [{status: :complete}, {status: :verifying, review_status: :rejected}, {status: :verifying, lookups: :stopped}].each do |state|
            @import.update!(state)
            assert_empty RequestLookups.call(import: @import).data[:requested], state.inspect
            @import.update!(status: :verifying, review_status: :pending, lookups: :open)
          end
          assert_nil editions.first.reload.lookup_requested_at
        end

        test "a call that does nothing never builds a gate" do
          waiting_editions(1)
          @import.update!(status: :complete)
          ::Books::Goodreads::FetchGate.unstub(:new)
          ::Books::Goodreads::FetchGate.expects(:new).never

          RequestLookups.call(import: @import)
        end

        test "nothing is queued when the surrounding transaction rolls back" do
          edition = waiting_editions(1).first
          ::Books::Goodreads::FetchPageJob.expects(:request).never

          ActiveRecord::Base.transaction(requires_new: true) do
            RequestLookups.call(import: @import)
            raise ActiveRecord::Rollback
          end

          assert_nil edition.reload.lookup_requested_at
        end

        def sibling_of(edition, import:, **attributes)
          goodreads_edition(goodreads_book_id: edition.goodreads_book_id, title: "Sibling", signature: "sibling|anna brenner", **attributes)
            .tap do |sibling|
              sibling.update!(verification: :pending, pending_import: import)
              import.rows.create!(row_number: import.rows.count + 1, goodreads_edition: sibling)
            end
        end

        test "a second edition that starts waiting after its id was asked for takes the id's time, with no second request" do
          first = waiting_editions(1).first
          RequestLookups.call(import: @import)
          travel 5.minutes
          second = sibling_of(first, import: @import)
          ::Books::Goodreads::FetchPageJob.expects(:request).never

          assert_empty RequestLookups.call(import: @import).data[:requested]
          assert_equal first.reload.lookup_requested_at, second.reload.lookup_requested_at
        end

        test "an id is ready only when none of its waiting editions must still be left alone" do
          first = waiting_editions(1).first
          first.update!(lookup_after: 1.hour.from_now)
          second = sibling_of(first, import: @import)

          assert_empty RequestLookups.call(import: @import).data[:requested]
          assert_nil second.reload.lookup_requested_at

          travel 61.minutes

          assert_equal [first.goodreads_book_id], RequestLookups.call(import: @import).data[:requested]
          assert_equal [Time.current, Time.current], [first.reload.lookup_requested_at, second.reload.lookup_requested_at]
        end

        test "two imports sharing an id cannot both ask for it" do
          other = ::Books::GoodreadsImport.create!(user: users(:regular_user), status: :verifying)
          shared = waiting_editions(1).first
          other.rows.create!(row_number: 1, goodreads_edition: shared)
          # The other import takes its turn once ours has chosen what to ask
          # for and before it locks the editions.
          fired = false
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
            next if fired || !payload[:sql].include?("MIN(books_goodreads_editions.id)")

            fired = true
            RequestLookups.call(import: other)
          end
          ::Books::Goodreads::FetchPageJob.expects(:request).with([shared.goodreads_book_id]).once

          requested = RequestLookups.call(import: @import).data[:requested]

          assert_empty requested
          assert fired
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber)
        end

        # Runs the block once, right after the first query whose SQL contains
        # the fragment: the moment another transaction could change the
        # editions. Returns the subscriber (to unsubscribe) and a fired? check.
        def after_query(fragment, &change)
          fired = false
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
            next if fired || !payload[:sql].include?(fragment)

            fired = true
            change.call
          end
          [subscriber, -> { fired }]
        end

        CANDIDATES = "MIN(books_goodreads_editions.id)"
        IN_LINE = 'MIN("books_goodreads_editions"."lookup_requested_at")'

        test "an edition settled between choosing and locking is neither requested nor returned" do
          edition = waiting_editions(1).first
          ::Books::Goodreads::FetchPageJob.expects(:request).never
          subscriber, fired = after_query(CANDIDATES) { edition.update_columns(verification: ::Books::GoodreadsEdition.verifications[:verified]) }

          assert_empty RequestLookups.call(import: @import).data[:requested]
          assert fired.call
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber)
        end

        test "an edition told to wait between choosing and locking keeps its wait and is not requested" do
          edition = waiting_editions(1).first
          wait = 1.hour.from_now
          ::Books::Goodreads::FetchPageJob.expects(:request).never
          subscriber, fired = after_query(CANDIDATES) { edition.update_columns(lookup_after: wait) }

          assert_empty RequestLookups.call(import: @import).data[:requested]
          assert fired.call
          assert_equal [nil, wait], [edition.reload.lookup_requested_at, edition.lookup_after]
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber)
        end

        test "an id in line that is put back between choosing and locking does not stamp this import's sibling" do
          first = waiting_editions(1).first
          first.update!(lookup_requested_at: 1.hour.ago)
          second = sibling_of(first, import: @import)
          ::Books::Goodreads::FetchPageJob.expects(:request).never
          subscriber, fired = after_query(IN_LINE) { first.update_columns(lookup_requested_at: nil, lookup_after: 1.hour.from_now) }

          assert_empty RequestLookups.call(import: @import).data[:requested]
          assert fired.call
          assert_nil second.reload.lookup_requested_at
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber)
        end

        test "takes its edition locks in a single statement" do
          first = waiting_editions(1).first
          first.update!(lookup_requested_at: 1.hour.ago)
          sibling_of(first, import: @import)
          waiting_editions(3)
          locks = []
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
            locks << payload[:sql] if payload[:sql].include?("FOR UPDATE") && payload[:sql].include?("books_goodreads_editions")
          end

          RequestLookups.call(import: @import)

          assert_equal 1, locks.size
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber)
        end

        test "the import lock does not block the foreign-key check of a hand-over to it" do
          waiting_editions(1)
          statements = []
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
            statements << payload[:sql] if payload[:sql].include?('FROM "books_goodreads_imports"') && payload[:sql].include?("FOR ")
          end

          RequestLookups.call(import: @import)

          assert_equal ["FOR NO KEY UPDATE"], statements.map { |sql| sql[/FOR [A-Z ]+/] }.uniq
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber)
        end

        test "only editions still waiting are asked for" do
          verified = waiting_editions(1).first
          verified.update!(verification: :verified)

          assert_empty RequestLookups.call(import: @import).data[:requested]
        end

        test "for_goodreads_id asks for the next lookups of every running import with a row on the id, and of no other" do
          edition = waiting_editions(1).first
          other_import = ::Books::GoodreadsImport.create!(user: users(:regular_user), status: :verifying)
          waiting_editions(1, import: other_import)
          waiting_editions(1)
          finished = ::Books::GoodreadsImport.create!(user: users(:admin_user), status: :complete)
          finished.rows.create!(row_number: 1, goodreads_edition: edition)
          asked = []
          RequestLookups.stubs(:call).with { |import:, **| asked << import.id }

          RequestLookups.for_goodreads_id(edition.goodreads_book_id)

          assert_equal [@import.id], asked
          asked.clear
          other_import.rows.create!(row_number: 2, goodreads_edition: edition)

          RequestLookups.for_goodreads_id(edition.goodreads_book_id)

          assert_equal [@import.id, other_import.id].sort, asked.sort
        end

        test "for_goodreads_id applies the stop rule to each import before asking it for lookups" do
          edition = waiting_editions(1).first
          order = sequence("turns")
          StopLookups.expects(:call).with(import: @import).in_sequence(order)
          RequestLookups.expects(:call).with(import: @import).in_sequence(order)

          RequestLookups.for_goodreads_id(edition.goodreads_book_id)
        end

        test "for_goodreads_id lets one import's error stop neither the others nor the caller" do
          edition = waiting_editions(1).first
          other_import = ::Books::GoodreadsImport.create!(user: users(:regular_user), status: :verifying)
          other_import.rows.create!(row_number: 1, goodreads_edition: edition)
          asked = []
          RequestLookups.stubs(:call).with { |import:, **| asked << import.id }.raises(RuntimeError, "boom").then.returns(nil)
          Rails.logger.expects(:error).with(regexp_matches(/boom/))

          RequestLookups.for_goodreads_id(edition.goodreads_book_id)

          assert_equal 2, asked.size
        end

        test "for_goodreads_id re-raises Postgres errors" do
          edition = waiting_editions(1).first
          RequestLookups.stubs(:call).raises(ActiveRecord::StatementInvalid, "connection lost")

          assert_raises(ActiveRecord::StatementInvalid) { RequestLookups.for_goodreads_id(edition.goodreads_book_id) }
        end
      end
    end
  end
end
