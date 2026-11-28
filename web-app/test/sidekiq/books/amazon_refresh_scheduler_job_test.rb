# frozen_string_literal: true

require "test_helper"

class Books::AmazonRefreshSchedulerJobTest < ActiveSupport::TestCase
  setup do
    @settings = Rails.configuration.x.buy_links
    @original = @settings.books_refresh_enabled
    @settings.books_refresh_enabled = true
    Sidekiq::Queue.stubs(:new).with("amazon_refresh").returns(stub(size: 0))
  end

  teardown { @settings.books_refresh_enabled = @original }

  test "does nothing when the switch is off" do
    @settings.books_refresh_enabled = false
    Books::AmazonRefreshDueQuery.expects(:new).never
    Sidekiq::Testing.fake! { Books::AmazonRefreshSchedulerJob.new.perform }
  end

  test "does nothing while Amazon refreshing is paused" do
    Books::AmazonRefreshPause.stubs(:remaining).returns(60.0)
    Books::AmazonRefreshDueQuery.expects(:new).never
    Sidekiq::Testing.fake! { Books::AmazonRefreshSchedulerJob.new.perform }
  end

  test "does nothing at or above low water" do
    Sidekiq::Queue.stubs(:new).with("amazon_refresh").returns(stub(size: @settings.scheduler_low_water))
    Books::AmazonRefreshDueQuery.expects(:new).never
    Sidekiq::Testing.fake! do
      Books::AmazonRefreshJob.jobs.clear
      Books::AmazonRefreshSchedulerJob.new.perform
      assert_empty Books::AmazonRefreshJob.jobs
    end
  end

  test "enqueues one job per due id" do
    Books::AmazonRefreshDueQuery.expects(:new).with(limit: @settings.scheduler_batch_size).returns(stub(call: [3, 1, 2]))
    Sidekiq::Testing.fake! do
      Books::AmazonRefreshJob.jobs.clear
      Books::AmazonRefreshSchedulerJob.new.perform
      assert_equal [[3], [1], [2]], Books::AmazonRefreshJob.jobs.map { |j| j["args"] }
    end
  end
end
