# frozen_string_literal: true

require "test_helper"

class Books::Covers::SweepBookJobTest < ActiveSupport::TestCase
  Sweep = Services::Books::Covers::Sweep

  setup do
    @book = Books::Book.create!(title: "Catch-22")
    @in_flight = Sweep::InFlight.new(redis: Books::OpenLibrary::FakeRedis.new)
    Sweep::InFlight.stubs(:new).returns(@in_flight)
    @in_flight.add([@book.id])
    Sweep::Candidates.stubs(:eligible?).returns(true)
  end

  def result(status, goodreads_book_id: nil)
    Sweep::RunBook::Result.new(success?: true, errors: [], data: {status: status, goodreads_book_id: goodreads_book_id, enrichment: nil})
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
    Sweep::RunBook.expects(:call).with(book: @book, fetched: false).returns(result(:done))

    assert_empty perform(@book.id)
    assert_empty @in_flight.ids
  end

  test "a book needing a page queues the fetch and stays in flight" do
    Sweep::RunBook.stubs(:call).returns(result(:needs_fetch, goodreads_book_id: 168668))

    assert_equal [[@book.id, 168668]], perform(@book.id)
    assert_equal [@book.id], @in_flight.ids
  end

  test "after a fetch it runs with fetched: true and clears the mark" do
    Sweep::RunBook.expects(:call).with(book: @book, fetched: true).returns(result(:done))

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
end
