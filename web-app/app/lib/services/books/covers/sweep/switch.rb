# frozen_string_literal: true

module Services
  module Books
    module Covers
      module Sweep
        # Whether the cover sweep runs right now. Two levers: the deploy-time setting
        # (config.x.book_covers.sweep_enabled, on in production unless
        # BOOKS_COVER_SWEEP_ENABLED is 0 or false) and a pause flag in Redis that
        # `books:covers:sweep[pause]` and `[resume]` flip without a deploy. A paused
        # sweep's jobs clear their marks and stop, as a disabled one's do.
        class Switch
          KEY = "covers:sweep:paused"

          def self.running?(redis: nil)
            Rails.application.config.x.book_covers.sweep_enabled && !new(redis: redis).paused?
          end

          def initialize(redis: nil)
            @redis = redis || REDIS_POOL
          end

          def paused? = with_redis { |redis| redis.get(KEY).present? }

          def pause! = with_redis { |redis| redis.set(KEY, Time.current.utc.iso8601) }

          def resume! = with_redis { |redis| redis.del(KEY) }

          private

          def with_redis(&block)
            @redis.respond_to?(:with) ? @redis.with(&block) : yield(@redis)
          end
        end
      end
    end
  end
end
