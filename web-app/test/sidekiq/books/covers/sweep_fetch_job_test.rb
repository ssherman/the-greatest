# frozen_string_literal: true

require "test_helper"

class Books::Covers::SweepFetchJobTest < ActiveSupport::TestCase
  Sweep = Services::Books::Covers::Sweep
  FETCH = Services::Books::GoodreadsPages::FetchPage
  GR_ID = 168668
  PRIOR = {"attempts" => [{"source" => "edition", "url" => "https://example.com/e.jpg", "outcome" => "applied", "reason" => nil}],
           "applied" => true, "applied_reason" => "edition"}.freeze

  setup do
    freeze_time
    @settings = Rails.application.config.x.book_covers
    @original = @settings.sweep_enabled
    @settings.sweep_enabled = true
    @switch = Services::Books::Covers::Sweep::Switch.new(redis: Books::OpenLibrary::FakeRedis.new)
    Services::Books::Covers::Sweep::Switch.stubs(:new).returns(@switch)
    @book = Books::Book.create!(title: "Catch-22")
    @in_flight = Sweep::InFlight.new(redis: Books::OpenLibrary::FakeRedis.new)
    @budget = Sweep::FetchBudget.new(redis: Books::OpenLibrary::FakeRedis.new)
    @fetching = Sweep::Fetching.new(redis: Books::OpenLibrary::FakeRedis.new)
    @parked = Sweep::Parked.new(redis: Books::OpenLibrary::FakeRedis.new)
    Sweep::Parked.stubs(:new).returns(@parked)
    config = ActiveSupport::OrderedOptions.new.merge(fetch_interval: 15, daily_fetch_cap: 1_500, block_cooldown: 6.hours.to_i)
    @gate = Books::Goodreads::FetchGate.new(redis: Books::OpenLibrary::FakeRedis.new, config: config)
    Sweep::InFlight.stubs(:new).returns(@in_flight)
    Sweep::FetchBudget.stubs(:new).returns(@budget)
    Sweep::Fetching.stubs(:new).returns(@fetching)
    Books::Goodreads::FetchGate.stubs(:new).returns(@gate)
    Sweep::Candidates.stubs(:eligible?).returns(true)
    @in_flight.add([@book.id])
  end

  teardown { @settings.sweep_enabled = @original }

  def fetched(outcome)
    FETCH::Result.new(success?: true, data: {outcome: outcome, page: nil}, errors: [])
  end

  def cap = @settings.sweep_daily_goodreads_fetches

  def perform(*args)
    Sidekiq::Testing.fake! do
      Books::Covers::SweepBookJob.jobs.clear
      Books::Covers::SweepFetchJob.jobs.clear
      Books::Covers::SweepFetchJob.new.perform(@book.id, GR_ID, *args)
      [Books::Covers::SweepBookJob.jobs, Books::Covers::SweepFetchJob.jobs]
    end
  end

  test "runs on the goodreads_fetch queue" do
    assert_equal "goodreads_fetch", Books::Covers::SweepFetchJob.get_sidekiq_options["queue"].to_s
  end

  test "an answered page hands the book and its prior to the book_covers queue, spending one reservation" do
    FETCH.expects(:call).with(goodreads_book_id: GR_ID, refresh: true).returns(fetched(:found))

    books, fetches = perform(false, 1, PRIOR)

    assert_equal [[@book.id, true, PRIOR]], books.map { |job| job["args"] }
    assert_empty fetches
    assert_equal [@book.id], @in_flight.ids
    assert_empty @fetching.ids
    assert_equal cap - 1, @budget.remaining
  end

  test "not_found and unparseable pages also go on to the book job" do
    [:not_found, :unparseable].each do |outcome|
      travel 1.minute # past the gate spacing from the previous fetch
      FETCH.stubs(:call).returns(fetched(outcome))

      books, = perform

      assert_equal [[@book.id, true, nil]], books.map { |job| job["args"] }, outcome.to_s
    end
  end

  test "a block is reported to the gate, clears the marks and writes no row" do
    FETCH.stubs(:call).returns(fetched(:blocked))

    books, fetches = perform

    assert_empty books
    assert_empty fetches
    assert_empty @in_flight.ids
    assert_empty @fetching.ids
    assert @gate.blocked?
    assert_equal 0, @book.enrichments.count
  end

  test "a turn already held (due) takes nothing from the budget" do
    FETCH.stubs(:call).returns(fetched(:found))

    perform(true)

    assert_equal cap, @budget.remaining
  end

  test "a refused reservation takes no budget, releases its slot and parks the book without scheduling it" do
    @gate.block!
    FETCH.expects(:call).never

    _, fetches = perform(false, 2, PRIOR)

    assert_empty fetches
    assert_equal [[@book.id, [@book.id, GR_ID, false, 2, PRIOR]]], @parked.pop_oldest(5)
    assert_equal cap, @budget.remaining
    assert_empty @fetching.ids
    assert_equal [@book.id], @in_flight.ids
  end

  test "a granted wait takes one reservation, keeps its slot and comes back due" do
    @gate.reserve
    FETCH.expects(:call).never

    books, fetches = perform

    assert_empty books
    assert_equal [[@book.id, GR_ID, true, 1, nil]], fetches.map { |job| job["args"] }
    assert_equal cap - 1, @budget.remaining
    assert_equal [@book.id], @fetching.ids
  end

  test "a full set of waiting fetches parks the job without reserving, taking budget or rescheduling" do
    @fetching.claim(1)
    @fetching.claim(2)
    @fetching.claim(3)
    @gate.expects(:reserve).never
    FETCH.expects(:call).never

    books, fetches = perform(false, 2, PRIOR)

    assert_empty books
    assert_empty fetches
    assert_equal [[@book.id, [@book.id, GR_ID, false, 2, PRIOR]]], @parked.pop_oldest(5)
    assert_equal cap, @budget.remaining
    assert_equal [1, 2, 3], @fetching.ids.sort
    assert_equal [@book.id], @in_flight.ids
  end

  test "a spent day parks the job: no reservation, no reschedule" do
    cap.times { @budget.take! }
    FETCH.expects(:call).never
    @gate.expects(:reserve).never

    books, fetches = perform

    assert_empty books
    assert_empty fetches
    assert_equal [@book.id], @parked.ids
    assert_equal [@book.id], @in_flight.ids
    assert_empty @fetching.ids
  end

  test "retries exhausted clear the slot, the mark and the parked entry" do
    @fetching.claim(@book.id)
    @parked.add(@book.id, [@book.id, GR_ID])

    Books::Covers::SweepFetchJob.sidekiq_retries_exhausted_block.call({"args" => [@book.id, GR_ID]}, RuntimeError.new)

    assert_empty @in_flight.ids
    assert_empty @fetching.ids
    assert_empty @parked.ids
  end

  test "a rescheduled job's mark outlives the old ttl" do
    travel 23.hours
    @gate.reserve
    Sweep::Parked.stubs(:new).returns(@parked)

    perform
    travel 2.hours

    assert_includes @in_flight.ids, @book.id
  end

  test "while the sweep is off it clears both marks and does not reschedule" do
    @settings.sweep_enabled = false
    @fetching.claim(@book.id)
    FETCH.expects(:call).never
    @gate.expects(:reserve).never

    books, fetches = perform

    assert_empty books
    assert_empty fetches
    assert_empty @in_flight.ids
    assert_empty @fetching.ids
  end

  test "a book covered meanwhile is dropped before reserving" do
    Sweep::Candidates.stubs(:eligible?).returns(false)
    @fetching.claim(@book.id)
    @gate.expects(:reserve).never
    FETCH.expects(:call).never

    books, fetches = perform

    assert_empty books
    assert_empty fetches
    assert_empty @in_flight.ids
    assert_empty @fetching.ids
    assert_equal cap, @budget.remaining
  end

  test "a book deleted while waiting clears the marks and returns quietly" do
    id = @book.id
    @book.destroy!
    FETCH.expects(:call).never

    Sidekiq::Testing.fake! { Books::Covers::SweepFetchJob.new.perform(id, GR_ID) }

    assert_empty @in_flight.ids
    assert_empty @fetching.ids
  end

  test "an unavailable or down fetcher is tried again in an hour, keeping the mark and the prior" do
    [:unavailable, :fetcher_down].each do |outcome|
      travel 1.minute
      FETCH.stubs(:call).returns(fetched(outcome))

      books, fetches = perform(false, 1, PRIOR)

      assert_empty books, outcome.to_s
      assert_equal [[@book.id, GR_ID, false, 2, PRIOR]], fetches.map { |job| job["args"] }, outcome.to_s
      assert_equal Time.current.to_f + 3600, fetches.first["at"], outcome.to_s
      assert_equal [@book.id], @in_flight.ids, outcome.to_s
      assert_empty @fetching.ids, outcome.to_s
    end
  end

  test "it gives up after the configured attempts: marks cleared, no row" do
    FETCH.stubs(:call).returns(fetched(:unavailable))

    books, fetches = perform(false, @settings.sweep_fetch_attempts)

    assert_empty books
    assert_empty fetches
    assert_empty @in_flight.ids
    assert_empty @fetching.ids
    assert_equal 0, @book.enrichments.count
  end

  test "the whole split path keeps the edition apply: applied/download_failed with both attempts" do
    Sweep::Candidates.stubs(:eligible?).returns(true)
    @book.authors << Books::Author.create!(name: "Joseph Heller")
    @book.identifiers.create!(identifier_type: :books_work_goodreads_id, value: GR_ID.to_s)
    edition = @book.editions.create!(title: "ed", book_binding: :paperback, language: languages(:english), metadata: {})
    image = edition.images.build(primary: true, metadata: {"source" => "amazon"})
    image.file.attach(io: StringIO.new(Vips::Image.black(120, 180).write_to_buffer(".jpg")), filename: "e.jpg", content_type: "image/jpeg",
      metadata: {"width" => 120, "height" => 180, "identified" => true, "analyzed" => true})
    image.save!
    FETCH.stubs(:call).returns(fetched(:found))
    ::Services::Books::Covers::SafeDownload.stubs(:call).raises(::Services::Books::Covers::SafeDownload::Error.new("download_failed"))

    Sidekiq::Testing.fake! do
      Books::Covers::SweepBookJob.jobs.clear
      Books::Covers::SweepFetchJob.jobs.clear
      Books::Covers::SweepBookJob.new.perform(@book.id)
      fetch_args = @parked.pop_oldest(1).sole.last # the scheduler would pop it
      create_page! # what the fetch stores
      Books::Covers::SweepFetchJob.new.perform(*fetch_args)
      book_args = Books::Covers::SweepBookJob.jobs.sole["args"]
      Books::Covers::SweepBookJob.new.perform(*book_args)
    end

    row = @book.enrichments.where(kind: "books.cover", provider: "sweep").sole
    assert_equal ["applied", "download_failed"], [row.outcome, row.reason]
    assert_equal ["edition", "goodreads"], row.facts["attempts"].map { |attempt| attempt["source"] || "edition" }
  end

  private

  def create_page!
    page = Books::GoodreadsPage.create!(goodreads_book_id: GR_ID, outcome: :found, fetched_at: Time.current, source: :fetched,
      parser_version: Books::Goodreads::BookPage::VERSION, title: "Catch-22", cover_url: "https://example.com/gr.jpg", series: [],
      authors: [{"name" => "Joseph Heller", "role" => "Author", "primary" => true}])
    page.html.attach(io: StringIO.new(Zlib.gzip("<html></html>")), filename: "p.html.gz", content_type: "application/gzip", identify: false)
    true
  end
end
