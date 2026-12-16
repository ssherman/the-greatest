# frozen_string_literal: true

require "test_helper"

class Books::Goodreads::FetchPageJobTest < ActiveSupport::TestCase
  include GoodreadsImportHelper

  FETCH = Services::Books::GoodreadsPages::FetchPage

  # CI has no Redis: the gate runs on FakeRedis, with the clock frozen.
  # Sidekiq runs inline in tests, so the jobs this one queues are stubbed.
  setup do
    freeze_time
    config = ActiveSupport::OrderedOptions.new.merge(fetch_interval: 15, daily_fetch_cap: 1_500, block_cooldown: 6.hours.to_i)
    @gate = Books::Goodreads::FetchGate.new(redis: Books::OpenLibrary::FakeRedis.new, config: config)
    Books::Goodreads::FetchGate.stubs(:new).returns(@gate)
    Books::Goodreads::SettleEditionsJob.stubs(:perform_async)
    # Run inline, a rescheduled job would run again at once, under a frozen
    # clock, forever.
    Books::Goodreads::FetchPageJob.stubs(:perform_in)
    @import = Books::GoodreadsImport.create!(user: users(:editor_user), status: :verifying)
    @edition = goodreads_edition(verification: :pending, lookup_requested_at: Time.current)
    @row = @import.rows.create!(row_number: 1, goodreads_edition: @edition)
    @id = @edition.goodreads_book_id
    # What happens after a give-up has its own tests.
    Services::Books::GoodreadsImports::RunImport.stubs(:resume_waiting)
  end

  def postponed_until(time)
    @edition.reload
    assert_nil @edition.lookup_requested_at
    assert_equal time, @edition.lookup_after
    assert_equal 0, @row.reload.lookup_failures
  end

  def fetched(outcome)
    FETCH::Result.new(success?: true, data: {outcome: outcome, page: nil}, errors: [])
  end

  test "request settles an id whose page is cached and fetches the rest" do
    goodreads_page(goodreads_book_id: 97_000_001)
    Books::Goodreads::SettleEditionsJob.expects(:perform_async).with(97_000_001)
    Books::Goodreads::FetchPageJob.expects(:perform_async).with(97_000_002)

    Books::Goodreads::FetchPageJob.request([97_000_001, 97_000_002])
  end

  test "request fetches an id whose only page was copied from the old site" do
    goodreads_page(goodreads_book_id: 97_000_001, source: :legacy)
    Books::Goodreads::SettleEditionsJob.expects(:perform_async).never
    Books::Goodreads::FetchPageJob.expects(:perform_async).with(97_000_001)

    Books::Goodreads::FetchPageJob.request([97_000_001])
  end

  test "an id whose only page was copied from the old site is fetched, then settled" do
    goodreads_page(goodreads_book_id: @id, source: :legacy)
    FETCH.expects(:call).with(goodreads_book_id: @id).returns(fetched(:found))
    Books::Goodreads::SettleEditionsJob.expects(:perform_async).once.with(@id)

    Books::Goodreads::FetchPageJob.new.perform(@id)
  end

  test "runs on the goodreads_fetch queue with three retries" do
    options = Books::Goodreads::FetchPageJob.get_sidekiq_options

    assert_equal ["goodreads_fetch", 3], [options["queue"].to_s, options["retry"]]
  end

  test "fetches at once when the line is free, then settles the id's editions" do
    FETCH.expects(:call).with(goodreads_book_id: @id).returns(fetched(:found))
    Books::Goodreads::SettleEditionsJob.expects(:perform_async).with(@id)

    Books::Goodreads::FetchPageJob.new.perform(@id)

    assert_equal 15, @gate.spacing_wait
  end

  test "a job whose turn came late still waits out the gap since the last fetch began" do
    @gate.started!
    travel 5.seconds
    FETCH.expects(:call).never
    Books::Goodreads::FetchPageJob.expects(:perform_in).with(10, @id, true, 1)

    Books::Goodreads::FetchPageJob.new.perform(@id, true)
  end

  test "a busy line reschedules the job for its turn instead of waiting in a thread" do
    @gate.reserve
    FETCH.expects(:call).never
    Books::Goodreads::FetchPageJob.expects(:perform_in).with(15, @id, true, 1)

    Books::Goodreads::FetchPageJob.new.perform(@id)
  end

  test "a job on its turn fetches without reserving another" do
    2.times { @gate.reserve }
    FETCH.expects(:call).returns(fetched(:found))
    Books::Goodreads::FetchPageJob.expects(:perform_in).never

    Books::Goodreads::FetchPageJob.new.perform(@id, true)
  end

  test "an id already answered is settled without a fetch" do
    goodreads_page(goodreads_book_id: @id)
    FETCH.expects(:call).never
    Books::Goodreads::SettleEditionsJob.expects(:perform_async).with(@id)

    Books::Goodreads::FetchPageJob.new.perform(@id)
  end

  test "an id nothing waits on is not fetched" do
    @edition.update!(verification: :not_needed)
    FETCH.expects(:call).never
    Books::Goodreads::SettleEditionsJob.expects(:perform_async).never

    Books::Goodreads::FetchPageJob.new.perform(@id)
  end

  test "a refused turn settles nothing; the editions wait until the gate reopens, or 10 minutes when it does not say" do
    FETCH.expects(:call).never
    Books::Goodreads::SettleEditionsJob.expects(:perform_async).never

    @gate.stubs(:reserve).returns(Books::Goodreads::FetchGate::Reservation.new(wait: nil, refusal: :daily_cap))
    Books::Goodreads::FetchPageJob.new.perform(@id)
    postponed_until(10.minutes.from_now)

    @gate.unstub(:reserve)
    @edition.update!(lookup_requested_at: Time.current, lookup_after: nil)
    @gate.block!
    Books::Goodreads::FetchPageJob.new.perform(@id)
    postponed_until(6.hours.from_now)
  end

  test "a refusal leaves an id with only an older unverified book as it is" do
    book = Books::Book.create!(title: "The Quiet Year", provisional: true)
    older = goodreads_edition(book: book, resolution: :created, verification: :unverified, resolved_at: 1.day.ago)
    @edition.update!(verification: :not_needed)
    @gate.block!
    Books::Goodreads::SettleEditionsJob.expects(:perform_async).never

    assert_no_changes -> { older.reload.attributes } do
      Books::Goodreads::FetchPageJob.new.perform(older.goodreads_book_id)
    end
  end

  test "a block that began while the job waited for its turn stops it, and the editions wait for the block to end" do
    @gate.block!
    FETCH.expects(:call).never
    Books::Goodreads::SettleEditionsJob.expects(:perform_async).never

    Books::Goodreads::FetchPageJob.new.perform(@id, true)

    postponed_until(6.hours.from_now)
  end

  test "a challenge page stops all fetching for the cooldown, and the editions wait it out without a failure" do
    FETCH.stubs(:call).returns(fetched(:blocked))
    Books::Goodreads::SettleEditionsJob.expects(:perform_async).never

    Books::Goodreads::FetchPageJob.new.perform(@id, true)

    assert @gate.blocked?
    postponed_until(6.hours.from_now)
  end

  test "a block counts against no book, however long it lasts" do
    FETCH.stubs(:call).returns(fetched(:blocked))
    Books::Goodreads::FetchPageJob.new.perform(@id, true)
    travel 2.days
    @edition.update!(lookup_requested_at: Time.current, lookup_after: nil)

    Books::Goodreads::FetchPageJob.new.perform(@id, true)

    assert_equal [0, "pending"], [@row.reload.lookup_failures, @row.outcome]
    assert_not_nil @edition.reload.lookup_after
  end

  test "a fetcher that cannot fetch makes the editions wait an hour, counting nothing" do
    FETCH.stubs(:call).returns(fetched(:fetcher_down))
    Books::Goodreads::SettleEditionsJob.expects(:perform_async).never

    Books::Goodreads::FetchPageJob.new.perform(@id, true)

    postponed_until(1.hour.from_now)
    assert_not @gate.blocked?
  end

  test "three days of a fetcher that refuses connections count nothing against the book" do
    refused = ::PageFetcher::Client.new
    refused.stubs(:fetch).raises(::PageFetcher::Exceptions::NetworkError.new("Connection failed: refused"))
    ::PageFetcher::Client.stubs(:new).returns(refused)

    3.times do
      @edition.update!(lookup_requested_at: Time.current, lookup_after: nil)
      Books::Goodreads::FetchPageJob.new.perform(@id, true, Rails.application.config.x.goodreads.fetch_attempts)
      travel 1.day
    end

    assert_equal [0, "pending"], [@row.reload.lookup_failures, @row.outcome]
  end

  test "a page that was not found is an answer: the editions settle" do
    FETCH.stubs(:call).returns(fetched(:not_found))
    Books::Goodreads::SettleEditionsJob.expects(:perform_async).with(@id)

    Books::Goodreads::FetchPageJob.new.perform(@id, true)
  end

  test "an unrecognizable page counts a failed day, and the import is resumed; the gate stays open" do
    FETCH.stubs(:call).returns(fetched(:unparseable))
    Books::Goodreads::SettleEditionsJob.expects(:perform_async).never
    Services::Books::GoodreadsImports::RunImport.expects(:resume_waiting).with(goodreads_book_id: @id)

    Books::Goodreads::FetchPageJob.new.perform(@id, true)

    assert_not @gate.blocked?
    assert_equal [1, nil, 24.hours.from_now], [@row.reload.lookup_failures, @edition.reload.lookup_requested_at, @edition.lookup_after]
  end

  test "no answer tries again through the line, and counts a failed day only on the third try" do
    FETCH.stubs(:call).returns(fetched(:unavailable))
    Books::Goodreads::FetchPageJob.expects(:perform_async).with(@id, false, 2)
    Books::Goodreads::SettleEditionsJob.expects(:perform_async).never
    Services::Books::GoodreadsImports::RunImport.expects(:resume_waiting).never

    Books::Goodreads::FetchPageJob.new.perform(@id, true, 1)

    assert_equal [0, false], [@row.reload.lookup_failures, @edition.reload.lookup_requested_at.nil?]
    Services::Books::GoodreadsImports::RunImport.expects(:resume_waiting).with(goodreads_book_id: @id)
    travel 15.seconds
    Books::Goodreads::FetchPageJob.new.perform(@id, true, 3)
    assert_not @gate.blocked?
    assert_equal [1, nil], [@row.reload.lookup_failures, @edition.reload.lookup_requested_at]
  end

  test "a try with no answer goes to the back of the line, and its wait starts again" do
    @edition.update!(lookup_requested_at: 20.hours.ago)
    FETCH.stubs(:call).returns(fetched(:unavailable))
    Books::Goodreads::FetchPageJob.expects(:perform_async).with(@id, false, 2)

    Books::Goodreads::FetchPageJob.new.perform(@id, true, 1)

    assert_equal Time.current, @edition.reload.lookup_requested_at
  end

  test "giving up on an id lets every import with a row on it ask for its next lookups" do
    FETCH.stubs(:call).returns(fetched(:unparseable))
    Services::Books::GoodreadsImports::RequestLookups.expects(:for_goodreads_id).with(@id)

    Books::Goodreads::FetchPageJob.new.perform(@id, true)
  end
end
