# frozen_string_literal: true

require "test_helper"

class Books::Covers::SweepBookJobTest < ActiveSupport::TestCase
  Sweep = Services::Books::Covers::Sweep

  setup do
    @settings = Rails.application.config.x.book_covers
    @original = @settings.sweep_enabled
    @settings.sweep_enabled = true
    @switch = Services::Books::Covers::Sweep::Switch.new(redis: Books::OpenLibrary::FakeRedis.new)
    Services::Books::Covers::Sweep::Switch.stubs(:new).returns(@switch)
    @book = Books::Book.create!(title: "Catch-22")
    @fetching = Sweep::Fetching.new(redis: Books::OpenLibrary::FakeRedis.new)
    @parked = Sweep::Parked.new(redis: Books::OpenLibrary::FakeRedis.new)
    Sweep::Parked.stubs(:new).returns(@parked)
    Sweep::Fetching.stubs(:new).returns(@fetching)
    @in_flight = Sweep::InFlight.new(redis: Books::OpenLibrary::FakeRedis.new)
    Sweep::InFlight.stubs(:new).returns(@in_flight)
    @in_flight.add([@book.id])
    Sweep::Candidates.stubs(:eligible?).returns(true)
  end

  teardown { @settings.sweep_enabled = @original }

  PRIOR = {"attempts" => [{"source" => "edition", "outcome" => "applied"}], "applied" => true, "applied_reason" => "edition"}.freeze

  def result(status, goodreads_book_id: nil, prior: nil)
    Sweep::RunBook::Result.new(success?: true, errors: [], data: {status: status, goodreads_book_id: goodreads_book_id, enrichment: nil, prior: prior})
  end

  def perform(*args)
    Sidekiq::Testing.fake! do
      Books::Covers::SweepFetchJob.jobs.clear
      Books::Covers::SweepBookJob.new.perform(*args)
      Books::Covers::SweepFetchJob.jobs.map { |job| job["args"] }
    end
  end

  test "runs on the book_covers queue" do
    assert_equal "book_covers", Books::Covers::SweepBookJob.get_sidekiq_options["queue"].to_s
  end

  test "a finished book clears its mark" do
    Sweep::RunBook.expects(:call).with(book: @book, fetched: false, prior: nil).returns(result(:done))

    assert_empty perform(@book.id)
    assert_empty @in_flight.ids
  end

  test "a book needing a page is parked with the fetch job's args, not enqueued" do
    Sweep::RunBook.stubs(:call).returns(result(:needs_fetch, goodreads_book_id: 168668, prior: PRIOR))

    assert_empty perform(@book.id)
    assert_equal [[@book.id, [@book.id, 168668, false, 1, PRIOR]]], @parked.pop_oldest(5)
    assert_equal [@book.id], @in_flight.ids
  end

  test "after a fetch it runs with fetched: true and clears the mark" do
    Sweep::RunBook.expects(:call).with(book: @book, fetched: true, prior: nil).returns(result(:done))

    assert_empty perform(@book.id, true)
    assert_empty @in_flight.ids
  end

  test "a needs_fetch answer after a fetch is treated as done, never queued again" do
    Sweep::RunBook.stubs(:call).returns(result(:needs_fetch, goodreads_book_id: 1))

    assert_empty perform(@book.id, true)
    assert_empty @in_flight.ids
  end

  test "a book deleted since it was enqueued clears the mark and does not raise" do
    id = @book.id
    @book.destroy!
    Sweep::RunBook.expects(:call).never

    assert_empty perform(id)
    assert_empty @in_flight.ids
  end

  test "a book no longer eligible clears the mark without running" do
    Sweep::Candidates.stubs(:eligible?).returns(false)
    Sweep::RunBook.expects(:call).never

    assert_empty perform(@book.id)
    assert_empty @in_flight.ids
  end

  test "the prior from the fetch job goes back into the run" do
    Sweep::RunBook.expects(:call).with(book: @book, fetched: true, prior: PRIOR).returns(result(:done))

    perform(@book.id, true, PRIOR)
  end

  test "a paused sweep clears the book's marks and runs nothing" do
    @switch.pause!
    @fetching.claim(@book.id)
    Sweep::RunBook.expects(:call).never

    assert_empty perform(@book.id)
    assert_empty @in_flight.ids
    assert_empty @fetching.ids
  end

  test "while the sweep is off it clears both marks and does nothing" do
    @settings.sweep_enabled = false
    @fetching.claim(@book.id)
    Sweep::RunBook.expects(:call).never

    assert_empty perform(@book.id)
    assert_empty @in_flight.ids
    assert_empty @fetching.ids
  end

  test "retries exhausted clear the slot, the mark and the parked entry" do
    @fetching.claim(@book.id)
    @parked.add(@book.id, [@book.id, 1])

    Books::Covers::SweepBookJob.sidekiq_retries_exhausted_block.call({"args" => [@book.id]}, RuntimeError.new)

    assert_empty @in_flight.ids
    assert_empty @fetching.ids
    assert_empty @parked.ids
  end
end
