# frozen_string_literal: true

module Services
  module Books
    module Covers
      module Sweep
        # The books the sweep has handed to a job and not yet finished, so the
        # scheduler does not hand the same book out twice. A Redis hash of book
        # id to expiry epoch: a job that dies leaves a mark that lapses on its
        # own after in_flight_ttl. Hash commands only, so CI's FakeRedis can stand
        # in.
        class InFlight
          KEY = "covers:sweep:in_flight"

          def initialize(redis: nil)
            @redis = redis || REDIS_POOL
          end

          def add(ids)
            ids = Array(ids)
            return if ids.empty?

            expiry = expires_at
            with_redis { |redis| ids.each { |id| redis.hset(KEY, id.to_s, expiry) } }
          end

          # Live marks only; lapsed fields are dropped as they are read.
          def ids
            fields = with_redis { |redis| redis.hgetall(KEY) }
            expired, live = fields.partition { |_, expiry| expiry.to_i <= Time.current.to_i }
            with_redis { |redis| redis.hdel(KEY, *expired.map(&:first)) } if expired.any?
            live.map { |id, _| id.to_i }
          end

          def remove(id)
            with_redis { |redis| redis.hdel(KEY, id.to_s) }
          end

          # Pushes one mark's expiry out again; a mark already gone stays gone.
          def touch(id)
            return unless ids.include?(id.to_i)

            with_redis { |redis| redis.hset(KEY, id.to_s, expires_at) }
          end

          private

          def expires_at = Time.current.to_i + Rails.application.config.x.book_covers.in_flight_ttl.to_i

          def with_redis(&block)
            @redis.respond_to?(:with) ? @redis.with(&block) : yield(@redis)
          end
        end
      end
    end
  end
end
