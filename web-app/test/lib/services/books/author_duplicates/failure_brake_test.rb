# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module AuthorDuplicates
      class FailureBrakeTest < ActiveSupport::TestCase
        def attempt(at)
          author = ::Books::Author.create!(name: "Author #{::Books::Author.count}")
          ::Books::AuthorDuplicateCheck.create!(author: author, attempted_at: at)
        end

        test "counts checks attempted within the last hour and not older ones" do
          2.times { attempt(10.minutes.ago) }
          attempt(2.hours.ago)
          ::Books::AuthorDuplicateCheck.create!(author: ::Books::Author.create!(name: "Never"), attempted_at: nil)

          assert_equal 2, FailureBrake.recent_failures
          refute FailureBrake.on?
        end

        test "is on at the limit and off just below it" do
          (FailureBrake::LIMIT - 1).times { attempt(5.minutes.ago) }
          refute FailureBrake.on?

          attempt(5.minutes.ago)
          assert FailureBrake.on?
        end
      end
    end
  end
end
