# frozen_string_literal: true

module Services
  module Books
    module Covers
      module Sweep
        # How many Goodreads page fetches the sweep has spent today (UTC) against
        # sweep_daily_goodreads_fetches. One Redis hash per day, counted with
        # hincrby; the day's key outlives it by a day and then expires.
        class FetchBudget
          MEMORY = 2 * 86_400

          def initialize(redis: nil)
            @redis = redis || REDIS_POOL
          end

          def spent? = remaining <= 0

          def remaining = [cap - count, 0].max

          # Counts one fetch and returns the day's total.
          def take!
            key = self.key
            with_redis do |redis|
              total = redis.hincrby(key, "count", 1)
              redis.expire(key, MEMORY)
              total
            end
          end

          private

          def cap = Rails.application.config.x.book_covers.sweep_daily_goodreads_fetches.to_i

          def count = with_redis { |redis| redis.hgetall(key) }["count"].to_i

          def key = "covers:sweep:goodreads:#{Time.current.utc.strftime("%Y-%m-%d")}"

          def with_redis(&block)
            @redis.respond_to?(:with) ? @redis.with(&block) : yield(@redis)
          end
        end
      end
    end
  end
end
