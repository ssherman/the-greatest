# frozen_string_literal: true

require "test_helper"

class Books::Covers::SweepFetchJobTest < ActiveSupport::TestCase
  Sweep = Services::Books::Covers::Sweep
  FETCH = Services::Books::GoodreadsPages::FetchPage

  setup do
    freeze_time
    @book = Books::Book.create!(title: "Catch-22")
    @in_flight = Sweep::InFlight.new(redis: Books::OpenLibrary::FakeRedis.new)
    @budget = Sweep::FetchBudget.new(redis: Books::OpenLibrary::FakeRedis.new)
    config = ActiveSupport::OrderedOptions.new.merge(fetch_interval: 15, daily_fetch_cap: 1_500, block_cooldown: 6.hours.to_i)
    @gate = Books::Goodreads::FetchGate.new(redis: Books::OpenLibrary::FakeRedis.new, config: config)
    Sweep::InFlight.stubs(:new).returns(@in_flight)
    Sweep::FetchBudget.stubs(:new).returns(@budget)
    Books::Goodreads::FetchGate.stubs(:new).returns(@gate)
    @in_flight.add([@book.id])
  end

  def fetched(outcome)
    FETCH::Result.new(success?: true, data: {outcome: outcome, page: nil}, errors: [])
  end

  def perform(*args)
    Sidekiq::Testing.fake! do
      Books::Covers::SweepBookJob.jobs.clear
      Books::Covers::SweepFetchJob.jobs.clear
      Books::Covers::SweepFetchJob.new.perform(@book.id, 168668, *args)
      [Books::Covers::SweepBookJob.jobs, Books::Covers::SweepFetchJob.jobs]
    end
  end

  test "runs on the goodreads_fetch queue" do
    assert_equal "goodreads_fetch", Books::Covers::SweepFetchJob.get_sidekiq_options["queue"].to_s
  end

  test "an answered page hands the book to the book_covers queue and spends the budget" do
    FETCH.expects(:call).with(goodreads_book_id: 168668, refresh: true).returns(fetched(:found))

    books, fetches = perform

    assert_equal [[@book.id, true]], books.map { |job| job["args"] }
    assert_empty fetches
    assert_equal [@book.id], @in_flight.ids
    assert_equal Rails.application.config.x.book_covers.sweep_daily_goodreads_fetches - 1, @budget.remaining
  end

  test "not_found and unparseable pages also go on to the book job" do
    [:not_found, :unparseable].each do |outcome|
      travel 1.minute # past the gate spacing from the previous fetch
      FETCH.stubs(:call).returns(fetched(outcome))

      books, = perform(true)

      assert_equal [[@book.id, true]], books.map { |job| job["args"] }, outcome.to_s
    end
  end

  test "a block is reported to the gate, clears the mark and writes no row" do
    FETCH.stubs(:call).returns(fetched(:blocked))

    books, fetches = perform

    assert_empty books
    assert_empty fetches
    assert_empty @in_flight.ids
    assert @gate.blocked?
    assert_equal 0, @book.enrichments.count
  end

  test "fetcher_down and unavailable clear the mark and queue nothing" do
    [:fetcher_down, :unavailable].each do |outcome|
      travel 1.minute
      @in_flight.add([@book.id])
      FETCH.stubs(:call).returns(fetched(outcome))

      books, = perform(true)

      assert_empty books, outcome.to_s
      assert_empty @in_flight.ids, outcome.to_s
    end
  end

  test "a spent day waits for the next UTC midnight and keeps the mark" do
    Rails.application.config.x.book_covers.sweep_daily_goodreads_fetches.times { @budget.take! }
    FETCH.expects(:call).never

    books, fetches = perform

    assert_empty books
    assert_equal [[@book.id, 168668]], fetches.map { |job| job["args"] }
    assert_equal Time.current.utc.tomorrow.beginning_of_day.to_f, fetches.first["at"]
    assert_equal [@book.id], @in_flight.ids
  end

  test "a busy line reschedules the job as due" do
    @gate.reserve
    FETCH.expects(:call).never

    books, fetches = perform

    assert_empty books
    assert_equal [[@book.id, 168668, true]], fetches.map { |job| job["args"] }
    assert_equal [@book.id], @in_flight.ids
  end

  test "a refused turn waits for the gate to reopen" do
    @gate.block!
    FETCH.expects(:call).never

    _, fetches = perform

    assert_equal [[@book.id, 168668]], fetches.map { |job| job["args"] }
    assert_equal @gate.reopens_at.to_f, fetches.first["at"]
    assert_equal [@book.id], @in_flight.ids
  end

  test "a book deleted while waiting clears the mark and returns quietly" do
    id = @book.id
    @book.destroy!
    FETCH.expects(:call).never

    Sidekiq::Testing.fake! { Books::Covers::SweepFetchJob.new.perform(id, 168668) }

    assert_empty @in_flight.ids
  end
end
