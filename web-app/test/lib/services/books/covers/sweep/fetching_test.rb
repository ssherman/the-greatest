require "test_helper"

module Services
  module Books
    module Covers
      module Sweep
        class FetchingTest < ActiveSupport::TestCase
          setup do
            @fetching = Fetching.new(redis: ::Books::OpenLibrary::FakeRedis.new)
          end

          test "claims up to the configured cap, then refuses a new book" do
            cap = Rails.application.config.x.book_covers.sweep_max_waiting_fetches
            (1..cap).each { |id| assert @fetching.claim(id) }

            assert_not @fetching.claim(cap + 1)
            assert_equal (1..cap).to_a, @fetching.ids.sort
          end

          test "a book that already holds a slot keeps it when the set is full" do
            Rails.application.config.x.book_covers.sweep_max_waiting_fetches.times { |i| @fetching.claim(i + 1) }

            assert @fetching.claim(1)
          end

          test "release frees a slot" do
            Rails.application.config.x.book_covers.sweep_max_waiting_fetches.times { |i| @fetching.claim(i + 1) }
            @fetching.release(2)

            assert @fetching.claim(99)
          end

          test "a lapsed claim no longer counts" do
            Rails.application.config.x.book_covers.sweep_max_waiting_fetches.times { |i| @fetching.claim(i + 1) }

            travel_to(Rails.application.config.x.book_covers.in_flight_ttl.from_now + 1.minute) do
              assert_empty @fetching.ids
              assert @fetching.claim(99)
            end
          end
        end
      end
    end
  end
end
