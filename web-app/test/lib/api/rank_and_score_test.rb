require "test_helper"

module Api
  class RankAndScoreTest < ActiveSupport::TestCase
    test "score is normalized to a Float" do
      value = RankAndScore.new(rank: 1, score: BigDecimal("3873.16"))

      assert_equal 1, value.rank
      assert_equal 3873.16, value.score
      assert_kind_of Float, value.score
    end

    test "score is nil whenever rank is nil" do
      assert_nil RankAndScore.new(rank: nil, score: BigDecimal("12.5")).score
    end

    test "score is nil when score is nil" do
      assert_nil RankAndScore.new(rank: 3, score: nil).score
    end

    test "of nil is none, with both fields nil" do
      assert_equal RankAndScore.none, RankAndScore.of(nil)
      assert_equal [nil, nil], [RankAndScore.none.rank, RankAndScore.none.score]
    end

    test "of a ranked item reads its rank and score" do
      value = RankAndScore.of(RankedItem.new(rank: 2, score: 90))

      assert_equal [2, 90.0], [value.rank, value.score]
    end
  end
end
