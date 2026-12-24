# frozen_string_literal: true

require "test_helper"
require Rails.root.join("lib/error_tracking/flood_cap").to_s

module ErrorTracking
  class FloodCapTest < ActiveSupport::TestCase
    setup do
      @now = Time.utc(2026, 12, 23, 12)
      @cap = FloodCap.new(clock: -> { @now })
    end

    test "allows 30 of the same error an hour" do
      assert_equal 30, 40.times.count { @cap.allow?("a") }
    end

    test "a different error still goes through" do
      40.times { @cap.allow?("a") }

      assert @cap.allow?("b")
    end

    test "allows 200 errors an hour in total" do
      assert_equal 200, 300.times.count { |i| @cap.allow?("error-#{i}") }
    end

    test "refused copies do not use up the total" do
      500.times { @cap.allow?("a") }

      assert_equal 170, 300.times.count { |i| @cap.allow?("error-#{i}") }
    end

    test "nothing resets before the hour is up" do
      40.times { @cap.allow?("a") }
      @now += 59.minutes

      refute @cap.allow?("a")
    end

    test "a new hour resets the count for one error and the total" do
      40.times { @cap.allow?("a") }
      300.times { |i| @cap.allow?("error-#{i}") }
      @now += 1.hour

      assert_equal 30, 40.times.count { @cap.allow?("a") }
      assert_equal 170, 300.times.count { |i| @cap.allow?("error-#{i}") }
    end
  end
end
