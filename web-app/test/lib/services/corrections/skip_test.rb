require "test_helper"

module Services
  module Corrections
    class SkipTest < ActiveSupport::TestCase
      setup do
        @correction = corrections(:war_and_peace_pending)
        @admin = users(:admin_user)
        @correction.update!(lease_token: "tok", lease_expires_at: 10.minutes.from_now)
      end

      test "moves a pending correction to needs_human with the reason" do
        result = Skip.call(correction: @correction, user: @admin, reason: "No tool", lease_token: "tok")

        assert_predicate result, :success?
        @correction.reload
        assert_equal ["needs_human", "No tool", nil], [@correction.status, @correction.resolution_notes, @correction.lease_token]
        assert @correction.correction_fields.all?(&:pending?)
      end

      test "an expired or wrong lease is a conflict" do
        assert_equal :conflict, Skip.call(correction: @correction, user: @admin, reason: "x", lease_token: "bad").errors.first[:code]
        @correction.update!(lease_expires_at: 1.minute.ago)
        assert_equal :conflict, Skip.call(correction: @correction, user: @admin, reason: "x", lease_token: "tok").errors.first[:code]
      end

      test "an already needs_human correction is a conflict" do
        held = corrections(:war_and_peace_needs_human)
        held.update!(lease_token: "tok", lease_expires_at: 10.minutes.from_now)

        result = Skip.call(correction: held, user: @admin, reason: "x", lease_token: "tok")

        assert_equal :conflict, result.errors.first[:code]
        assert_equal "No tool can change a cover.", held.reload.resolution_notes
      end

      test "a blank reason is invalid" do
        result = Skip.call(correction: @correction, user: @admin, reason: " ", lease_token: "tok")

        assert_equal :invalid, result.errors.first[:code]
        assert_predicate @correction.reload, :pending?
      end
    end
  end
end
