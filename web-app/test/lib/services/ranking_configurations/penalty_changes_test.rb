# frozen_string_literal: true

require "test_helper"

module Services
  module RankingConfigurations
    class PenaltyChangesTest < ActiveSupport::TestCase
      test "removes, adds and keeps untouched penalties from the base" do
        result = PenaltyChanges.merge(
          base: {1 => 30, 2 => 50},
          changes: {"2" => {"enabled" => false}, "3" => {"enabled" => true, "value" => 10}}
        )

        assert_equal({"1" => {"enabled" => true, "value" => 30}, "3" => {"enabled" => true, "value" => 10}}, result)
      end

      test "a value-only change keeps a penalty on with the new value and turns an off one on" do
        result = PenaltyChanges.merge(base: {1 => 30}, changes: {"1" => {"value" => 60}, 2 => {"value" => "15"}})

        assert_equal({"1" => {"enabled" => true, "value" => 60}, "2" => {"enabled" => true, "value" => 15}}, result)
      end

      test "string enabled flags of off remove the penalty" do
        result = PenaltyChanges.merge(base: {1 => 1, 2 => 2, 3 => 3}, changes: {"1" => {"enabled" => "0"}, "2" => {"enabled" => "false"}})

        assert_equal ["3"], result.keys
      end

      test "an enabled-only change on a penalty already on keeps its value" do
        result = PenaltyChanges.merge(base: {1 => 30}, changes: {"1" => {"enabled" => true}})

        assert_equal({"1" => {"enabled" => true, "value" => 30}}, result)
      end

      test "does not mutate its arguments" do
        base = {1 => 30}
        changes = {"1" => {"value" => 5}}
        PenaltyChanges.merge(base: base, changes: changes)

        assert_equal({1 => 30}, base)
        assert_equal({"1" => {"value" => 5}}, changes)
      end
    end
  end
end
