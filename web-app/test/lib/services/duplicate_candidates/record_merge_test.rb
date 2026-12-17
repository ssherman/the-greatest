require "test_helper"

module Services
  module DuplicateCandidates
    class RecordMergeTest < ActiveSupport::TestCase
      def setup
        @a = games_games(:resident_evil_4)
        @b = games_games(:resident_evil_4_remake)
        @c = games_games(:half_life_2)
        @type = "Games::Game"
      end

      test "marks the merged pair, repoints other pending pairs to the survivor and repoints decisions" do
        merged_pair = Flag.call(item_type: @type, ids: [@a.id, @b.id], source: :ai).data
        other_pair = Flag.call(item_type: @type, ids: [@a.id, @c.id], source: :ai).data
        decision = MatchDecision.create!(finder: "F", record: @a, outcome: :matched, confidence: :high, decided_by: :ai)

        result = RecordMerge.call(item_type: @type, source_id: @a.id, target_id: @b.id)

        assert result.success?
        assert merged_pair.reload.merged?
        assert_not_nil merged_pair.resolved_at
        other_pair.reload
        assert_equal [@b.id, @c.id].minmax, [other_pair.item_a_id, other_pair.item_b_id]
        assert other_pair.pending?
        assert_equal @b.id, decision.reload.record_id
        assert_equal @type, decision.record_type
      end

      test "stamps resolved_by and resolved_via from Current" do
        pair = Flag.call(item_type: @type, ids: [@a.id, @b.id], source: :ai).data
        admin = users(:admin_user)

        Current.set(acting_user: admin, acting_via: "api") do
          RecordMerge.call(item_type: @type, source_id: @a.id, target_id: @b.id)
        end

        pair.reload
        assert pair.merged?
        assert_equal admin, pair.resolved_by
        assert pair.resolved_via_api?
      end

      test "with no Current context the pair is merged with nil who/how" do
        pair = Flag.call(item_type: @type, ids: [@a.id, @b.id], source: :ai).data

        RecordMerge.call(item_type: @type, source_id: @a.id, target_id: @b.id)

        pair.reload
        assert pair.merged?
        assert_nil pair.resolved_by_id
        assert_nil pair.resolved_via
      end

      test "the stamp rolls back with the merger's transaction" do
        pair = Flag.call(item_type: @type, ids: [@a.id, @b.id], source: :ai).data

        ActiveRecord::Base.transaction do
          Current.set(acting_user: users(:admin_user), acting_via: "api") do
            RecordMerge.call(item_type: @type, source_id: @a.id, target_id: @b.id)
          end
          raise ActiveRecord::Rollback
        end

        pair.reload
        assert pair.pending?
        assert_nil pair.resolved_by_id
        assert_nil pair.resolved_via
      end

      test "drops a repointed pair that would collide with an existing row" do
        Flag.call(item_type: @type, ids: [@a.id, @c.id], source: :ai)
        survivor_pair = Flag.call(item_type: @type, ids: [@b.id, @c.id], source: :ai).data

        RecordMerge.call(item_type: @type, source_id: @a.id, target_id: @b.id)

        assert_equal [survivor_pair], DuplicateCandidate.where(item_type: @type).pending.to_a
      end

      test "leaves a not_duplicate pair that named the source alone" do
        row = Flag.call(item_type: @type, ids: [@a.id, @c.id], source: :ai).data
        row.update!(status: :not_duplicate)

        RecordMerge.call(item_type: @type, source_id: @a.id, target_id: @b.id)

        row.reload
        assert row.not_duplicate?
        assert_equal [@a.id, @c.id].minmax, [row.item_a_id, row.item_b_id]
      end

      test "a waiting pair re-pointed by a merge goes back to a fresh question" do
        Flag.call(item_type: @type, ids: [@a.id, @b.id], source: :ai)
        other = Flag.call(item_type: @type, ids: [@a.id, @c.id], source: :ai).data
        other.update_columns(needs_human_at: Time.current, needs_human_reason: "disputed", claims: 3)

        RecordMerge.call(item_type: @type, source_id: @a.id, target_id: @b.id)

        other.reload
        assert_nil other.needs_human_at
        assert_nil other.needs_human_reason
        assert_equal 0, other.claims
      end

      test "a held pair re-pointed by a merge keeps its lease" do
        Flag.call(item_type: @type, ids: [@a.id, @b.id], source: :ai)
        other = Flag.call(item_type: @type, ids: [@a.id, @c.id], source: :ai).data
        expires = 1.hour.from_now.change(usec: 0)
        other.update_columns(lease_token: "tok", lease_expires_at: expires, claimed_by_id: users(:admin_user).id)

        RecordMerge.call(item_type: @type, source_id: @a.id, target_id: @b.id)

        other.reload
        assert_equal ["tok", expires, users(:admin_user).id], [other.lease_token, other.lease_expires_at, other.claimed_by_id]
      end
    end
  end
end
