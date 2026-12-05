# frozen_string_literal: true

require "test_helper"

class Books::Covers::SweepSchedulerJobTest < ActiveSupport::TestCase
  Sweep = Services::Books::Covers::Sweep

  setup do
    @settings = Rails.application.config.x.book_covers
    @original = @settings.sweep_enabled
    @settings.sweep_enabled = true
    @in_flight = Sweep::InFlight.new(redis: Books::OpenLibrary::FakeRedis.new)
    Sweep::InFlight.stubs(:new).returns(@in_flight)
    Sidekiq::Queue.stubs(:new).with("book_covers").returns(stub(size: 0))
  end

  teardown { @settings.sweep_enabled = @original }

  def run_scheduler
    Sidekiq::Testing.fake! do
      Books::Covers::SweepBookJob.jobs.clear
      Books::Covers::SweepSchedulerJob.new.perform
      Books::Covers::SweepBookJob.jobs.map { |job| job["args"] }
    end
  end

  test "does nothing while the sweep is off" do
    @settings.sweep_enabled = false
    Sweep::Candidates.expects(:ids).never

    assert_empty run_scheduler
  end

  test "does nothing while the queue holds the low-water mark" do
    Sidekiq::Queue.stubs(:new).with("book_covers").returns(stub(size: @settings.sweep_low_water))
    Sweep::Candidates.expects(:ids).never

    assert_empty run_scheduler
  end

  test "enqueues a job for each candidate and marks them in flight" do
    Sweep::Candidates.expects(:ids).with(limit: @settings.sweep_batch_size, exclude: []).returns([3, 5])

    assert_equal [[3], [5]], run_scheduler
    assert_equal [3, 5], @in_flight.ids.sort
  end

  test "does not hand out a book already in flight" do
    @in_flight.add([3])
    Sweep::Candidates.expects(:ids).with(limit: @settings.sweep_batch_size, exclude: [3]).returns([5])

    assert_equal [[5]], run_scheduler
    assert_equal [3, 5], @in_flight.ids.sort
  end

  test "enqueues nothing when there are no candidates" do
    Sweep::Candidates.stubs(:ids).returns([])

    assert_empty run_scheduler
  end
end
