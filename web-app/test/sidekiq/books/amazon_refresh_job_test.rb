# frozen_string_literal: true

require "test_helper"

class Books::AmazonRefreshJobTest < ActiveSupport::TestCase
  setup do
    @book = books_books(:war_and_peace)
    @book.update_column(:amazon_enriched_at, nil)
    @limiter = mock("limiter")
    @limiter.stubs(:acquire!)
    @job = Books::AmazonRefreshJob.new(limiter: @limiter)
  end

  test "skips a book enriched within the last day" do
    @book.update_column(:amazon_enriched_at, 1.hour.ago)
    ::Services::Books::AmazonProductService.expects(:call).never
    @limiter.expects(:acquire!).never

    @job.perform(@book.id)
  end

  test "waits on the limiter before calling the service" do
    order = sequence("order")
    @limiter.expects(:acquire!).in_sequence(order)
    ::Services::Books::AmazonProductService.expects(:call).with(book: @book).in_sequence(order).returns({success: true})

    @job.perform(@book.id)
  end

  test "a locked result leaves amazon_enriched_at untouched" do
    ::Services::Books::AmazonProductService.stubs(:call).returns({success: false, locked: true, error: "locked"})

    @job.perform(@book.id)

    assert_nil @book.reload.amazon_enriched_at
  end

  test "success stamps amazon_enriched_at" do
    ::Services::Books::AmazonProductService.stubs(:call).returns({success: true})

    @job.perform(@book.id)

    assert_not_nil @book.reload.amazon_enriched_at
  end

  test "a permanent failure (the book cannot be searched) stamps amazon_enriched_at and raises" do
    ::Services::Books::AmazonProductService::PERMANENT_ERRORS.each do |error|
      @book.update_column(:amazon_enriched_at, nil)
      ::Services::Books::AmazonProductService.stubs(:call).returns({success: false, error: error})

      assert_raises(StandardError) { @job.perform(@book.id) }

      assert_not_nil @book.reload.amazon_enriched_at, error
    end
  end

  test "a buy-link sync failure raises without stamping, so the retry runs" do
    ::Services::Books::AmazonProductService.stubs(:call)
      .returns({success: false, error: "Buy link sync failed: PG::ConnectionBad: connection lost"})

    assert_raises(StandardError) { @job.perform(@book.id) }

    assert_nil @book.reload.amazon_enriched_at
  end

  test "an unexpected service error raises without stamping" do
    ::Services::Books::AmazonProductService.stubs(:call)
      .returns({success: false, error: "Amazon service error: undefined method"})

    assert_raises(StandardError) { @job.perform(@book.id) }

    assert_nil @book.reload.amazon_enriched_at
  end

  test "retries exhausted stamps amazon_enriched_at so a failure that never clears stops coming back" do
    Books::AmazonRefreshJob.sidekiq_retries_exhausted_block.call({"args" => [@book.id]}, RuntimeError.new("x"))

    assert_not_nil @book.reload.amazon_enriched_at
  end

  test "retries exhausted for a book that no longer exists does nothing" do
    assert_nothing_raised do
      Books::AmazonRefreshJob.sidekiq_retries_exhausted_block.call({"args" => [0]}, RuntimeError.new("x"))
    end
  end

  test "a transient failure raises without stamping" do
    ::Services::Books::AmazonProductService.stubs(:call).returns({success: false, error: "Amazon API search failed: timeout"})

    assert_raises(StandardError) { @job.perform(@book.id) }

    assert_nil @book.reload.amazon_enriched_at
  end

  test "an AI validation failure raises without stamping" do
    ::Services::Books::AmazonProductService.stubs(:call).returns({success: false, error: "AI validation failed: nope"})

    assert_raises(StandardError) { @job.perform(@book.id) }

    assert_nil @book.reload.amazon_enriched_at
  end

  test "a 429 writes the pause" do
    ::Services::Books::AmazonProductService.stubs(:call)
      .returns({success: false, error: "Amazon API search failed: Amazon responded 429"})
    ::Books::AmazonRefreshPause.expects(:start!)

    assert_raises(StandardError) { @job.perform(@book.id) }
  end

  test "reschedules itself without calling Amazon while paused" do
    ::Books::AmazonRefreshPause.stubs(:remaining).returns(120.0)
    ::Services::Books::AmazonProductService.expects(:call).never
    @limiter.expects(:acquire!).never

    Sidekiq::Testing.fake! do
      Books::AmazonRefreshJob.jobs.clear
      @job.perform(@book.id)

      assert_equal [[@book.id]], Books::AmazonRefreshJob.jobs.map { |j| j["args"] }
    end
  end

  test "builds a limiter from the refresh rate when none is injected" do
    ::DistributedRateLimiter.expects(:new).with(
      key: "amazon:refresh",
      limit: Rails.configuration.x.buy_links.refresh_books_per_minute,
      window: 60.0
    ).returns(@limiter)
    ::Services::Books::AmazonProductService.stubs(:call).returns({success: true})

    Books::AmazonRefreshJob.new.perform(@book.id)
  end
end
