require "test_helper"

module Services
  module Books
    module Covers
      module Sweep
        class SchedulerLockTest < ActiveSupport::TestCase
          setup do
            @lock = SchedulerLock.new(redis: ::Books::OpenLibrary::FakeRedis.new)
          end

          test "runs the block and releases the lock" do
            assert_equal :ran, @lock.synchronize { :ran }
            assert_equal :again, @lock.synchronize { :again }
          end

          test "does not run the block while the lock is held" do
            ran = false
            @lock.synchronize { assert_nil @lock.synchronize { ran = true } }

            assert_not ran
          end

          test "the lock lapses on its own" do
            freeze_time
            @lock.synchronize do
              travel SchedulerLock::TTL + 1
              assert_equal :ran, @lock.synchronize { :ran }
            end
          end
        end
      end
    end
  end
end
