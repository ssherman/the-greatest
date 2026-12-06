require "test_helper"

module Services
  module Books
    module Covers
      module Sweep
        class ParkedTest < ActiveSupport::TestCase
          setup do
            @parked = Parked.new(redis: ::Books::OpenLibrary::FakeRedis.new)
          end

          test "add, ids, size and remove" do
            @parked.add(1, [1, 10])
            @parked.add(2, [2, 20])

            assert_equal [1, 2], @parked.ids.sort
            assert_equal 2, @parked.size
            @parked.remove(1)
            assert_equal [2], @parked.ids
          end

          test "pop_oldest returns the oldest first with their args and removes them" do
            freeze_time
            @parked.add(1, [1, 10, false, 1, {"attempts" => []}])
            travel 1.minute
            @parked.add(2, [2, 20])
            travel 1.minute
            @parked.add(3, [3, 30])

            assert_equal [[1, [1, 10, false, 1, {"attempts" => []}]], [2, [2, 20]]], @parked.pop_oldest(2)
            assert_equal [3], @parked.ids
          end

          test "a pop only returns the ids it actually removed, so racing pops are disjoint" do
            redis = ::Books::OpenLibrary::FakeRedis.new
            parked = Parked.new(redis: redis)
            parked.add(1, [1])
            parked.add(2, [2])
            # Another popper removes book 1 between our read and our hdel.
            redis.stubs(:hdel).with(Parked::KEY, "1").returns(0)
            redis.stubs(:hdel).with(Parked::KEY, "2").returns(1)

            assert_equal [2], parked.pop_oldest(2).map(&:first)
          end

          test "pop_oldest of nothing or from an empty hash is empty" do
            assert_empty @parked.pop_oldest(3)
            @parked.add(1, [1])
            assert_empty @parked.pop_oldest(0)
            assert_equal 1, @parked.size
          end

          test "adding a book again keeps its first parked time" do
            freeze_time
            @parked.add(1, [1])
            travel 1.minute
            @parked.add(2, [2])
            travel 1.minute
            @parked.add(1, [1, "again"])

            assert_equal [1, [1, "again"]], @parked.pop_oldest(1).first
          end
        end
      end
    end
  end
end
