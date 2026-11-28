# frozen_string_literal: true

require "test_helper"

class Books::BookshopCheckSchedulerJobTest < ActiveSupport::TestCase
  setup do
    @settings = Rails.configuration.x.buy_links
    @original = @settings.bookshop_checks_enabled
    @settings.bookshop_checks_enabled = true
    Sidekiq::Queue.stubs(:new).with("bookshop_check").returns(stub(size: 0))
  end

  teardown { @settings.bookshop_checks_enabled = @original }

  test "does nothing when the switch is off" do
    @settings.bookshop_checks_enabled = false
    Books::BookshopCheckDueQuery.expects(:new).never
    Sidekiq::Testing.fake! { Books::BookshopCheckSchedulerJob.new.perform }
  end

  test "does nothing at or above low water" do
    Sidekiq::Queue.stubs(:new).with("bookshop_check").returns(stub(size: @settings.scheduler_low_water))
    Books::BookshopCheckDueQuery.expects(:new).never
    Sidekiq::Testing.fake! do
      Books::BookshopCheckJob.jobs.clear
      Books::BookshopCheckSchedulerJob.new.perform
      assert_empty Books::BookshopCheckJob.jobs
    end
  end

  test "enqueues one job per due id" do
    Books::BookshopCheckDueQuery.expects(:new).with(limit: @settings.scheduler_batch_size).returns(stub(call: [5, 4]))
    Sidekiq::Testing.fake! do
      Books::BookshopCheckJob.jobs.clear
      Books::BookshopCheckSchedulerJob.new.perform
      assert_equal [[5], [4]], Books::BookshopCheckJob.jobs.map { |j| j["args"] }
    end
  end
end
