require "test_helper"

module Services
  module Books
    module Covers
      module Sweep
        class FetchBudgetTest < ActiveSupport::TestCase
          setup do
            @redis = ::Books::OpenLibrary::FakeRedis.new
            @budget = FetchBudget.new(redis: @redis)
            Rails.application.config.x.book_covers.stubs(:sweep_daily_goodreads_fetches).returns(2)
          end

          test "take! counts and returns the day's total" do
            assert_equal [1, 2], [@budget.take!, @budget.take!]
          end

          test "spent? turns true at the configured cap and remaining reaches zero" do
            assert_equal [false, 2], [@budget.spent?, @budget.remaining]
            @budget.take!
            assert_equal [false, 1], [@budget.spent?, @budget.remaining]
            @budget.take!
            assert_equal [true, 0], [@budget.spent?, @budget.remaining]
          end

          test "the count resets on the next UTC day" do
            travel_to Time.utc(2026, 12, 5, 23, 0) do
              2.times { @budget.take! }
              assert @budget.spent?
            end

            travel_to Time.utc(2026, 12, 6, 0, 1) do
              assert_equal [false, 2], [@budget.spent?, @budget.remaining]
            end
          end

          test "the day's key is gone after two days" do
            travel_to Time.utc(2026, 12, 5, 12) do
              @budget.take!
              assert_equal "1", @redis.hgetall("covers:sweep:goodreads:2026-12-05")["count"]
            end

            travel_to Time.utc(2026, 12, 7, 13) do
              assert_empty @redis.hgetall("covers:sweep:goodreads:2026-12-05")
            end
          end
        end
      end
    end
  end
end
