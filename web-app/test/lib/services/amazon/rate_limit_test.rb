# frozen_string_literal: true

require "test_helper"

module Services
  module Amazon
    class RateLimitTest < ActiveSupport::TestCase
      test "does nothing when requests_per_second is nil" do
        Rails.application.config.x.amazon.stubs(:requests_per_second).returns(nil)
        DistributedRateLimiter.expects(:new).never

        assert_nil RateLimit.acquire!
      end

      test "a zero or negative rate disables the limiter instead of raising" do
        [0.0, -1.0].each do |rps|
          Rails.application.config.x.amazon.stubs(:requests_per_second).returns(rps)
          DistributedRateLimiter.expects(:new).never

          assert_nil RateLimit.acquire!
        end
      end

      test "acquires from the shared Amazon limiter" do
        Rails.application.config.x.amazon.stubs(:requests_per_second).returns(1.0)
        limiter = mock("limiter")
        DistributedRateLimiter.expects(:new)
          .with(has_entries(key: "amazon:creators_api", limit: 1, window: 1.0))
          .returns(limiter)
        limiter.expects(:acquire!)

        RateLimit.acquire!
      end

      test "rounds a fractional rate up to a whole-number limit" do
        Rails.application.config.x.amazon.stubs(:requests_per_second).returns(0.5)
        limiter = mock("limiter")
        DistributedRateLimiter.expects(:new)
          .with(has_entries(limit: 1, window: 2.0))
          .returns(limiter)
        limiter.expects(:acquire!)

        RateLimit.acquire!
      end
    end
  end
end
