# frozen_string_literal: true

module Services
  module Books
    module Covers
      module Sweep
        # A short lock so two SweepSchedulerJob runs (cron on a backed-up default
        # queue) never overlap. SET NX EX, released by token so a run that
        # outlived its lock never frees the next run's.
        class SchedulerLock
          KEY = "covers:sweep:scheduler_lock"
          TTL = 50

          def initialize(redis: nil)
            @redis = redis || REDIS_POOL
          end

          # Yields only when the lock was taken; returns the block's value, or nil.
          def synchronize
            token = SecureRandom.hex(8)
            return unless with_redis { |redis| redis.set(KEY, token, nx: true, ex: TTL) }

            begin
              yield
            ensure
              with_redis { |redis| redis.del(KEY) if redis.get(KEY) == token }
            end
          end

          private

          def with_redis(&block)
            @redis.respond_to?(:with) ? @redis.with(&block) : yield(@redis)
          end
        end
      end
    end
  end
end
