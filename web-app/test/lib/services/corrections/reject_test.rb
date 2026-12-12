require "test_helper"

module Services
  module Corrections
    class RejectTest < ActiveSupport::TestCase
      setup do
        @correction = corrections(:war_and_peace_pending)
        @admin = users(:admin_user)
      end

      test "rejects every field and closes the correction" do
        result = Reject.call(correction: @correction, user: @admin, note: "Spam")

        assert_predicate result, :success?
        @correction.reload
        assert_equal ["rejected", "Spam", @admin], [@correction.status, @correction.resolution_notes, @correction.resolved_by]
        assert @correction.correction_fields.all?(&:rejected?)
      end

      test "an api reject needs the live lease and a note" do
        @correction.update!(lease_token: "tok", lease_expires_at: 10.minutes.from_now)
        call = ->(**o) { Reject.call(correction: @correction, user: @admin, via: "api", **o) }

        assert_equal :conflict, call.call(note: "no", lease_token: "bad").errors.first[:code]
        assert_equal :invalid, call.call(note: "", lease_token: "tok").errors.first[:code]
        assert_predicate @correction.reload, :pending?

        assert_predicate call.call(note: "no", lease_token: "tok"), :success?
        assert_nil @correction.reload.lease_token
      end

      test "a resolved correction is a conflict" do
        result = Reject.call(correction: corrections(:crime_resolved), user: @admin, note: nil)

        assert_equal :conflict, result.errors.first[:code]
      end

      test "a reject with no note keeps a needs_human row's skip reason" do
        correction = corrections(:war_and_peace_needs_human)
        reason = correction.resolution_notes

        Reject.call(correction: correction, user: @admin, note: nil)

        assert_equal reason, correction.reload.resolution_notes
      end

      test "a needs_human correction can be rejected" do
        result = Reject.call(correction: corrections(:war_and_peace_needs_human), user: @admin, note: nil)

        assert_predicate result, :success?
      end
    end
  end
end
