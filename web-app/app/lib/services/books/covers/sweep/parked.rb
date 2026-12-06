# frozen_string_literal: true

module Services
  module Books
    module Covers
      module Sweep
        # The sweep books waiting for a Goodreads fetch (every slot taken, or the
        # day's budget spent). They are parked here, not scheduled, so waiting
        # costs nothing: SweepSchedulerJob pops them as slots and budget free up.
        # A Redis hash of book id to JSON {"args" => fetch job args, "parked_at" =>
        # epoch}. Hash commands only, so CI's FakeRedis can stand in.
        class Parked
          KEY = "covers:sweep:parked"

          def initialize(redis: nil)
            @redis = redis || REDIS_POOL
          end

          # A book parked again keeps its place in line.
          def add(book_id, args)
            parked_at = entries.dig(book_id.to_s, "parked_at") || Time.current.to_f
            with_redis { |redis| redis.hset(KEY, book_id.to_s, {"args" => args, "parked_at" => parked_at}.to_json) }
          end

          # Removes and returns up to count books, oldest first: [[book_id, args], ...].
          def pop_oldest(count)
            return [] unless count.to_i.positive?

            oldest = entries.sort_by { |id, entry| [entry["parked_at"], id.to_i] }.first(count)
            return [] if oldest.empty?

            # One hdel per id: only the caller whose hdel removed the field owns
            # the book, so overlapping pops never hand out the same one twice.
            won = with_redis { |redis| oldest.select { |id, _| redis.hdel(KEY, id).to_i == 1 } }
            won.map { |id, entry| [id.to_i, entry["args"]] }
          end

          # The longest-parked books, read-only: [[book_id, parked_at (Time)], ...].
          def oldest(count)
            entries.sort_by { |id, entry| [entry["parked_at"], id.to_i] }.first(count).map { |id, entry| [id.to_i, Time.zone.at(entry["parked_at"])] }
          end

          def ids = entries.keys.map(&:to_i)

          def size = entries.size

          def remove(book_id)
            with_redis { |redis| redis.hdel(KEY, book_id.to_s) }
          end

          private

          def entries
            with_redis { |redis| redis.hgetall(KEY) }.transform_values { |json| JSON.parse(json) }
          end

          def with_redis(&block)
            @redis.respond_to?(:with) ? @redis.with(&block) : yield(@redis)
          end
        end
      end
    end
  end
end
