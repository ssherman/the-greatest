require "test_helper"

module Services
  module WorkQueue
    class ClaimTest < ActiveSupport::TestCase
      include BookSubmissionReviewHelper

      setup do
        @admin = users(:admin_user)
        ::Books::BookSubmission.delete_all
        @given_up = []
        @drop = []
      end

      def queue
        given_up = @given_up
        drop = @drop
        Definition.new(
          model: ::Books::BookSubmission,
          claimable: -> { ::Books::BookSubmission.where(review_status: :pending) },
          order: [:created_at, :id],
          give_up: ->(ids) {
            given_up.concat(ids)
            ::Books::BookSubmission.where(id: ids).update_all(review_status: ::Books::BookSubmission.review_statuses[:needs_human])
          },
          keep: ->(row) { !drop.include?(row.id) }
        )
      end

      def claim(**options) = Claim.call(queue: queue, user: @admin, **options)

      test "hands out claimable rows oldest first under one token and marks them" do
        oldest = reviewable_submission(created_at: 3.days.ago)
        middle = reviewable_submission(created_at: 2.days.ago)
        reviewable_submission(created_at: 1.day.ago)

        result = claim(limit: 2)

        assert_success result
        assert_equal [oldest.id, middle.id], result.data[:items].map(&:id)
        token = result.data[:lease_token]
        assert_predicate token, :present?
        assert_in_delta 30.minutes.from_now.to_f, result.data[:lease_expires_at].to_f, 5
        [oldest, middle].each do |row|
          row.reload
          assert_equal [token, @admin.id, 1], [row.lease_token, row.claimed_by_id, row.claims]
          assert_in_delta 30.minutes.from_now.to_f, row.lease_expires_at.to_f, 5
        end
        assert_equal 1, result.data[:remaining]
      end

      test "a second claim never takes a leased row" do
        reviewable_submission(created_at: 3.days.ago)
        reviewable_submission(created_at: 2.days.ago)
        third = reviewable_submission(created_at: 1.day.ago)
        claim(limit: 2)

        result = claim

        assert_equal [third.id], result.data[:items].map(&:id)
      end

      test "an expired lease is claimable again" do
        row = lease(reviewable_submission, token: "old", expires_at: 1.minute.ago)
        row.update_columns(claims: 1)

        result = claim

        assert_equal [row.id], result.data[:items].map(&:id)
        row.reload
        assert_not_equal "old", row.lease_token
        assert_equal 2, row.claims
      end

      test "a row at max_claims goes to give_up and the batch is topped up" do
        exhausted = reviewable_submission(created_at: 4.days.ago)
        exhausted.update_columns(claims: 3)
        first = reviewable_submission(created_at: 3.days.ago)
        second = reviewable_submission(created_at: 2.days.ago)

        result = claim(limit: 2)

        assert_equal [exhausted.id], @given_up
        assert_equal [first.id, second.id], result.data[:items].map(&:id)
        assert_equal 3, exhausted.reload.claims
      end

      test "keep false drops a row and tops up" do
        dropped = reviewable_submission(created_at: 3.days.ago)
        first = reviewable_submission(created_at: 2.days.ago)
        second = reviewable_submission(created_at: 1.day.ago)
        @drop << dropped.id

        result = claim(limit: 2)

        assert_equal [first.id, second.id], result.data[:items].map(&:id)
      end

      test "scope narrows the pick and remaining" do
        mine = reviewable_submission(created_at: 3.days.ago)
        reviewable_submission(created_at: 2.days.ago)
        reviewable_submission(created_at: 1.day.ago)

        result = claim(scope: ->(relation) { relation.where(id: mine.id) })

        assert_equal [mine.id], result.data[:items].map(&:id)
        assert_equal 0, result.data[:remaining]
      end

      test "a nil user claims with no claimed_by" do
        row = reviewable_submission

        result = Claim.call(queue: queue, user: nil)

        assert_equal [row.id], result.data[:items].map(&:id)
        assert_nil row.reload.claimed_by_id
        assert_equal 1, row.claims
      end

      test "nothing to claim returns empty items and nil token" do
        result = claim

        assert_success result
        assert_empty result.data[:items]
        assert_nil result.data[:lease_token]
        assert_nil result.data[:lease_expires_at]
        assert_equal 0, result.data[:remaining]
      end

      test "limit outside 1..25 is invalid" do
        [0, 26, "5"].each do |limit|
          result = claim(limit: limit)

          assert_failure result, :invalid, "limit must be between 1 and 25"
        end
      end

      test "claim_columns are written on the rows handed out, before keep is asked" do
        exhausted = reviewable_submission(created_at: 2.days.ago)
        exhausted.update_columns(claims: 3)
        row = reviewable_submission(created_at: 1.day.ago)
        seen = []
        definition = queue
        definition.claim_columns = {review_status: :approved}
        definition.keep = ->(claimed) { seen << claimed.review_status }

        result = Claim.call(queue: definition, user: @admin)

        assert_equal ["approved"], seen
        assert_equal [[row.id, "approved", 1]], result.data[:items].map { |item| [item.id, item.review_status, item.claims] }
        assert_equal "needs_human", exhausted.reload.review_status
      end

      test "the pick locks only its own table and skips locked rows" do
        reviewable_submission
        queries = []
        subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| queries << payload[:sql] }
        claim
        assert queries.any? { |sql| sql.include?('FOR UPDATE OF "books_book_submissions" SKIP LOCKED') }
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      test "the definition defaults" do
        definition = Definition.new(model: ::Books::BookSubmission)

        assert_equal [:claims, 3, 30.minutes, {}], [definition.counter, definition.max_claims, definition.lease_duration, definition.claim_columns]
      end
    end
  end
end
