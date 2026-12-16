require "test_helper"

module Services
  module MatchDecisions
    class SkipTest < ActiveSupport::TestCase
      setup do
        @decision = match_decisions(:low_confidence_book_match)
        @user = users(:admin_user)
        @decision.update!(lease_token: "tok", lease_expires_at: 10.minutes.from_now, claims: 1)
      end

      def skip(decision = @decision, **options)
        Skip.call(decision: decision, user: @user, reason: "Cannot tell", lease_token: "tok", **options)
      end

      test "hands the decision to a person, keeping it open and clearing the lease" do
        result = skip

        assert_predicate result, :success?
        decision = result.data
        assert decision.needs_human_at.present?
        assert_equal "Cannot tell", decision.needs_human_reason
        assert_nil decision.lease_token
        assert_nil decision.lease_expires_at
        assert_nil decision.reviewed_at
        assert_predicate decision, :needs_person?
      end

      test "a late answer with the matching token still counts" do
        @decision.update!(lease_expires_at: 1.minute.ago)

        assert_predicate skip, :success?
      end

      test "another agent's live lease is a conflict and changes nothing" do
        before = @decision.reload.attributes
        result = skip(lease_token: "other")

        assert_equal :conflict, result.errors.first[:code]
        assert_equal before, @decision.reload.attributes
      end

      test "no token on a held decision is a conflict" do
        assert_equal :conflict, skip(lease_token: nil).errors.first[:code]
      end

      test "an unheld decision needs no token" do
        @decision.update!(lease_token: nil, lease_expires_at: nil)

        assert_predicate skip(lease_token: nil), :success?
      end

      test "the admin page needs no token" do
        assert_predicate skip(lease_token: nil, via: "admin_ui"), :success?
      end

      test "a decision already waiting for a person is a conflict" do
        @decision.update!(needs_human_at: 1.hour.ago, needs_human_reason: "first")

        assert_equal :conflict, skip.errors.first[:code]
        assert_equal "first", @decision.reload.needs_human_reason
      end

      test "a reviewed decision is a conflict" do
        reviewed = match_decisions(:reviewed_book_match)

        assert_equal :conflict, skip(reviewed).errors.first[:code]
        assert_nil reviewed.reload.needs_human_at
      end

      test "a decision never flagged for review is a conflict" do
        @decision.update!(needs_review: false)

        assert_equal :conflict, skip.errors.first[:code]
      end

      test "a blank reason and one of 1,001 characters are invalid" do
        [" ", "x" * 1001].each do |reason|
          result = skip(reason: reason)

          assert_equal :invalid, result.errors.first[:code]
        end
        assert_nil @decision.reload.needs_human_at
      end

      test "state and lease are judged before the reason" do
        assert_equal :conflict, skip(lease_token: "stale", reason: " ").errors.first[:code]
        reviewed = match_decisions(:reviewed_book_match)
        assert_equal :conflict, skip(reviewed, reason: " ").errors.first[:code]
      end
    end
  end
end
