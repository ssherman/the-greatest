# frozen_string_literal: true

require "test_helper"

module Services
  module DuplicateCandidates
    class QueueTest < ActiveSupport::TestCase
      setup do
        @admin = users(:admin_user)
        # Fixtures must not interfere: only what a test creates is pending.
        ::DuplicateCandidate.update_all(status: ::DuplicateCandidate.statuses[:not_duplicate])
        @books = Array.new(4) { |i| ::Books::Book.create!(title: "Queue book #{i}") }
        @authors = Array.new(3) { |i| ::Books::Author.create!(name: "Queue author #{i}") }
      end

      def pair(a, b, type: "Books::Book", **attrs)
        ids = [a.id, b.id].minmax
        ::DuplicateCandidate.create!({item_type: type, item_a_id: ids[0], item_b_id: ids[1], source: :ai}.merge(attrs))
      end

      def claimed_ids(**options) = Queue.claim(user: @admin, domain: :books, limit: 25, **options).data[:items].map(&:id)

      test "claims pending books pairs oldest first for an hour" do
        newer = pair(@books[0], @books[1], created_at: 1.day.ago)
        older = pair(@books[2], @books[3], created_at: 2.days.ago)
        games = pair(games_games(:resident_evil_4_remake), games_games(:half_life_2), type: "Games::Game")

        result = Queue.claim(user: @admin, domain: :books, limit: 25)

        assert result.success?
        assert_equal [older.id, newer.id], result.data[:items].map(&:id)
        assert_not_includes result.data[:items].map(&:id), games.id
        assert_in_delta 1.hour.from_now, result.data[:lease_expires_at], 5.seconds
        assert_equal 1, result.data[:items].map(&:claims).uniq.sole
        assert_equal @admin, older.reload.claimed_by
        assert_equal result.data[:lease_token], older.lease_token
      end

      test "never hands out what an agent cannot settle" do
        assert_not_includes claimed_ids, pair(@books[0], @books[1], status: :merged).id
        assert_not_includes claimed_ids, pair(@books[0], @books[2], status: :not_duplicate).id
        assert_not_includes claimed_ids, pair(@books[0], @books[3], needs_human_at: Time.current).id

        rebuilt = pair(@books[1], @books[2])
        ::Books::RepairVerdict.create!(kind: :reimport_mixed, subject_key: "reimport:mixed:#{@books[1].id}",
          payload: {"book_id" => @books[1].id}, decided_by: :rule, status: :approved)
        assert_not_includes claimed_ids, rebuilt.id
      end

      test "item_type narrows the claim and what remains" do
        pair(@books[0], @books[1])
        authors = pair(@authors[0], @authors[1], type: "Books::Author")

        result = Queue.claim(user: @admin, domain: :books, limit: 25, item_type: "Books::Author")

        assert_equal [authors.id], result.data[:items].map(&:id)
        assert_equal 0, result.data[:remaining]
      end

      test "waiting excludes held pairs and needing_a_person lists the given-up ones" do
        free = pair(@books[0], @books[1])
        held = pair(@books[2], @books[3], lease_token: "t", lease_expires_at: 1.hour.from_now)
        waiting = pair(@authors[0], @authors[1], type: "Books::Author", needs_human_at: Time.current)

        assert_equal [free.id], Queue.waiting(:books).pluck(:id)
        assert_includes Queue.claimable(:books).pluck(:id), held.id
        assert_equal [waiting.id], Queue.needing_a_person(:books).pluck(:id)
      end

      test "gives up after 3 claims" do
        row = pair(@books[0], @books[1])
        row.update_columns(claims: 3, lease_token: "old", lease_expires_at: 1.minute.ago)

        assert_empty claimed_ids

        row.reload
        assert_not_nil row.needs_human_at
        assert_equal "abandoned by agents", row.needs_human_reason
        assert_equal "old", row.lease_token
        assert_nil row.lease_expires_at
      end

      test "return_to_queue keeps the reason and makes the pair claimable" do
        row = pair(@books[0], @books[1])
        row.update_columns(needs_human_at: Time.current, needs_human_reason: "disputed", claims: 2)

        assert Queue.return_to_queue(row)

        row.reload
        assert_nil row.needs_human_at
        assert_equal 0, row.claims
        assert_equal "disputed", row.needs_human_reason
        assert_includes claimed_ids, row.id
      end

      test "return_to_queue refuses a pair that is not waiting for a person" do
        assert_not Queue.return_to_queue(pair(@books[0], @books[1]))
      end
    end
  end
end
