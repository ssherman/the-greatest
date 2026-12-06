# frozen_string_literal: true

module Services
  module Books
    module Covers
      module Sweep
        # The sweep books holding a reservation in the shared Goodreads line, at
        # most sweep_max_waiting_fetches at once, so the sweep cannot take every
        # ordinary turn the gate allows in a day. Same shape as InFlight: a Redis
        # hash of book id to expiry epoch, lapsing on its own. A slot is taken with
        # HSETNX and given back if the hash then holds more than the cap, so two
        # jobs cannot both take the last one.
        class Fetching
          KEY = "covers:sweep:fetching"

          def initialize(redis: nil)
            @redis = redis || REDIS_POOL
          end

          # True when the book holds a slot after the call (it may have held one already).
          def claim(id)
            live = ids
            if live.include?(id.to_i)
              with_redis { |redis| redis.hset(KEY, id.to_s, expires_at) }
              return true
            end
            return false if live.size >= cap

            return false unless with_redis { |redis| redis.hsetnx(KEY, id.to_s, expires_at) }
            return true if ids.size <= cap

            release(id)
            false
          end

          def release(id)
            with_redis { |redis| redis.hdel(KEY, id.to_s) }
          end

          # Live claims only; lapsed fields are dropped as they are read.
          def ids
            fields = with_redis { |redis| redis.hgetall(KEY) }
            expired, live = fields.partition { |_, expiry| expiry.to_i <= Time.current.to_i }
            with_redis { |redis| redis.hdel(KEY, *expired.map(&:first)) } if expired.any?
            live.map { |id, _| id.to_i }
          end

          private

          def cap = Rails.application.config.x.book_covers.sweep_max_waiting_fetches.to_i

          def expires_at = Time.current.to_i + Rails.application.config.x.book_covers.in_flight_ttl.to_i

          def with_redis(&block)
            @redis.respond_to?(:with) ? @redis.with(&block) : yield(@redis)
          end
        end
      end
    end
  end
end
