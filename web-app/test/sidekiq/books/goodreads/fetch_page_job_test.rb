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
    @edition = goodreads_edition(verification: :pending)
    @id = @edition.goodreads_book_id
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

  test "a spent daily cap or a block settles the editions, unverified, without fetching" do
    FETCH.expects(:call).never
    Books::Goodreads::SettleEditionsJob.expects(:perform_async).with(@id).twice

    @gate.stubs(:reserve).returns(Books::Goodreads::FetchGate::Reservation.new(wait: nil, refusal: :daily_cap))
    Books::Goodreads::FetchPageJob.new.perform(@id)
    @gate.unstub(:reserve)
    @gate.block!
    Books::Goodreads::FetchPageJob.new.perform(@id)
  end

  test "a block that began while the job waited for its turn stops it" do
    @gate.block!
    FETCH.expects(:call).never
    Books::Goodreads::SettleEditionsJob.expects(:perform_async).with(@id)

    Books::Goodreads::FetchPageJob.new.perform(@id, true)
  end

  test "a challenge page stops all fetching for the cooldown" do
    FETCH.stubs(:call).returns(fetched(:blocked))
    @gate.expects(:block!)

    Books::Goodreads::FetchPageJob.new.perform(@id, true)
  end

  test "an unrecognizable page settles its editions and leaves the gate open" do
    FETCH.stubs(:call).returns(fetched(:unparseable))
    Books::Goodreads::SettleEditionsJob.expects(:perform_async).with(@id)

    Books::Goodreads::FetchPageJob.new.perform(@id, true)

    assert_not @gate.blocked?
  end

  test "no answer tries again through the line, then leaves the edition to be created unverified" do
    FETCH.stubs(:call).returns(fetched(:unavailable))
    Books::Goodreads::FetchPageJob.expects(:perform_async).with(@id, false, 2)
    Books::Goodreads::SettleEditionsJob.expects(:perform_async).never

    Books::Goodreads::FetchPageJob.new.perform(@id, true, 1)

    Books::Goodreads::SettleEditionsJob.expects(:perform_async).with(@id)
    travel 15.seconds
    Books::Goodreads::FetchPageJob.new.perform(@id, true, 3)
    assert_not @gate.blocked?
  end
end
