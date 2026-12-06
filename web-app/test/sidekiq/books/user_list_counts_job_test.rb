# frozen_string_literal: true

require "test_helper"

module Books
  class UserListCountsJobTest < ActiveSupport::TestCase
    test "calls the counts service" do
      Services::Books::UserListCounts.expects(:call)
        .returns(Services::Books::UserListCounts::Result.new(success?: true, data: {updated: 0}, errors: []))
      UserListCountsJob.new.perform
    end

    test "runs on the low queue" do
      assert_equal "low", UserListCountsJob.get_sidekiq_options["queue"].to_s
    end
  end
end
