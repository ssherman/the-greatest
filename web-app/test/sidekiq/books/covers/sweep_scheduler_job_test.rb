# frozen_string_literal: true

require "test_helper"

class Books::Covers::SweepSchedulerJobTest < ActiveSupport::TestCase
  Sweep = Services::Books::Covers::Sweep

  setup do
    @settings = Rails.application.config.x.book_covers
    @original = @settings.sweep_enabled
    @original_max_parked = @settings.sweep_max_parked
    @settings.sweep_enabled = true
    @switch = Services::Books::Covers::Sweep::Switch.new(redis: Books::OpenLibrary::FakeRedis.new)
    Services::Books::Covers::Sweep::Switch.stubs(:new).returns(@switch)
    @in_flight = Sweep::InFlight.new(redis: Books::OpenLibrary::FakeRedis.new)
    Sweep::InFlight.stubs(:new).returns(@in_flight)
    @parked = Sweep::Parked.new(redis: Books::OpenLibrary::FakeRedis.new)
    @fetching = Sweep::Fetching.new(redis: Books::OpenLibrary::FakeRedis.new)
    @budget = Sweep::FetchBudget.new(redis: Books::OpenLibrary::FakeRedis.new)
    @lock = Sweep::SchedulerLock.new(redis: Books::OpenLibrary::FakeRedis.new)
    Sweep::SchedulerLock.stubs(:new).returns(@lock)
    Sweep::Parked.stubs(:new).returns(@parked)
    Sweep::Fetching.stubs(:new).returns(@fetching)
    Sweep::FetchBudget.stubs(:new).returns(@budget)
    gate_config = ActiveSupport::OrderedOptions.new.merge(fetch_interval: 15, daily_fetch_cap: 1_500, block_cooldown: 6.hours.to_i)
    @gate = Books::Goodreads::FetchGate.new(redis: Books::OpenLibrary::FakeRedis.new, config: gate_config)
    Books::Goodreads::FetchGate.stubs(:new).returns(@gate)
    Sweep::Candidates.stubs(:ids).returns([])
    Sidekiq::Queue.stubs(:new).with("book_covers").returns(stub(size: 0))
  end

  teardown do
    @settings.sweep_enabled = @original
    @settings.sweep_max_parked = @original_max_parked
  end

  def run_scheduler
    Sidekiq::Testing.fake! do
      Books::Covers::SweepBookJob.jobs.clear
      Books::Covers::SweepSchedulerJob.new.perform
      Books::Covers::SweepBookJob.jobs.map { |job| job["args"] }
    end
  end

  def run_pump
    Sidekiq::Testing.fake! do
      Books::Covers::SweepFetchJob.jobs.clear
      Books::Covers::SweepSchedulerJob.new.perform
      Books::Covers::SweepFetchJob.jobs.map { |job| job["args"] }
    end
  end

  def park(*ids)
    ids.each do |id|
      @parked.add(id, [id, id * 10, false, 1, nil])
      @in_flight.add([id])
    end
  end

  test "does nothing while the sweep is off" do
    @settings.sweep_enabled = false
    Sweep::Candidates.expects(:ids).never

    assert_empty run_scheduler
  end

  test "does nothing while the sweep is paused" do
    @switch.pause!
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

  test "pops only as many parked books as there are free fetching slots, oldest first" do
    freeze_time
    ids = [11, 12, 13]
    ids.each do |id|
      park(id)
      travel 1.second
    end
    @fetching.claim(1)
    @fetching.claim(2)

    assert_equal [[11, 110, false, 1, nil]], run_pump
    assert_equal [12, 13], @parked.ids.sort
  end

  test "pops none while the day's budget is spent" do
    park(11)
    @settings.sweep_daily_goodreads_fetches.times { @budget.take! }

    assert_empty run_pump
    assert_equal [11], @parked.ids
  end

  test "pops none while every slot is taken" do
    park(11)
    @settings.sweep_max_waiting_fetches.times { |i| @fetching.claim(100 + i) }

    assert_empty run_pump
  end

  test "a run that cannot take the scheduler lock does nothing" do
    park(11)
    @lock.synchronize do
      assert_empty run_pump
      assert_equal [11], @parked.ids
    end

    assert_equal [[11, 110, false, 1, nil]], run_pump
  end

  test "pops nothing while the gate is blocked, and pops again once it is clear" do
    park(11)
    @gate.block!

    assert_empty run_pump
    assert_equal [11], @parked.ids

    travel 7.hours
    assert_equal [[11, 110, false, 1, nil]], run_pump
  end

  test "pops nothing while the gate's ordinary line is spent for the day" do
    park(11)
    @gate.stubs(:reopens_at).returns(Time.current + 3.hours)

    assert_empty run_pump
    assert_equal [11], @parked.ids
  end

  test "re-marks every parked id in flight with a fresh ttl" do
    park(11, 12)
    @settings.sweep_max_waiting_fetches.times { |i| @fetching.claim(100 + i) }
    travel(23.hours) { run_pump }

    travel 2.hours
    assert_equal [11, 12], @in_flight.ids.sort
  end

  test "stops topping up new books at sweep_max_parked" do
    @settings.sweep_max_parked = 2
    park(11, 12)
    @settings.sweep_max_waiting_fetches.times { |i| @fetching.claim(100 + i) } # nothing pops
    Sweep::Candidates.expects(:ids).never

    assert_empty run_scheduler
  end

  test "tops up while below the parked limit, excluding in-flight and parked ids" do
    park(11)
    @in_flight.add([4])
    Sweep::Candidates.expects(:ids).with { |limit:, exclude:| limit == @settings.sweep_batch_size && exclude.sort == [4, 11] }.returns([5])

    assert_equal [[5]], run_scheduler
  end
end
