require "test_helper"

module Services
  module Books
    module Covers
      module Sweep
        class InFlightTest < ActiveSupport::TestCase
          setup do
            @redis = ::Books::OpenLibrary::FakeRedis.new
            @in_flight = InFlight.new(redis: @redis)
          end

          test "add makes ids appear and remove drops one" do
            @in_flight.add([1, 2, 3])
            assert_equal [1, 2, 3], @in_flight.ids.sort

            @in_flight.remove(2)
            assert_equal [1, 3], @in_flight.ids.sort
          end

          test "add of nothing writes nothing" do
            @in_flight.add([])
            assert_empty @in_flight.ids
          end

          test "a mark lapses after the ttl and is dropped from the hash" do
            @in_flight.add([1])
            travel_to(Rails.application.config.x.book_covers.in_flight_ttl.from_now + 1.minute) do
              assert_empty @in_flight.ids
              assert_empty @redis.hgetall(InFlight::KEY)
            end
          end

          test "touch pushes a live mark's expiry out" do
            @in_flight.add([1])
            ttl = Rails.application.config.x.book_covers.in_flight_ttl
            travel_to(ttl.from_now - 1.hour) { @in_flight.touch(1) }

            travel_to(ttl.from_now + 1.hour) { assert_equal [1], @in_flight.ids }
          end

          test "touch does not bring back a mark that is gone" do
            @in_flight.touch(9)
            assert_empty @in_flight.ids
          end
        end
      end
    end
  end
end
