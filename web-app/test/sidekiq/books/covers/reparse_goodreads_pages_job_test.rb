require "test_helper"

class Books::Covers::ReparseGoodreadsPagesJobTest < ActiveSupport::TestCase
  def make_page(id, version:, html: true, outcome: :found)
    page = ::Books::GoodreadsPage.create!(goodreads_book_id: id, source: :fetched, outcome: outcome,
      fetched_at: Time.utc(2026, 10, 4), parser_version: version, title: "T#{id}")
    if html
      page.html.attach(io: StringIO.new(Zlib.gzip("<html></html>")), filename: "p.html.gz", content_type: "application/gzip",
        identify: false, metadata: {analyzed: true})
    end
    page
  end

  setup do
    @old = [make_page(900_001, version: 2), make_page(900_002, version: 2)]
    @legacy = make_page(900_003, version: 2, html: false)
    @current = make_page(900_004, version: ::Books::Goodreads::BookPage::VERSION)
  end

  test "reparses each found page below the current version that has HTML, and leaves the others alone" do
    reparsed = []
    Services::Books::GoodreadsPages::Reparse.stubs(:call).with { |args| reparsed << args[:page].id }.returns(nil)

    Sidekiq::Testing.fake! do
      Books::Covers::ReparseGoodreadsPagesJob.jobs.clear
      Books::Covers::ReparseGoodreadsPagesJob.new.perform(@old.first.id - 1, 500)

      assert_empty Books::Covers::ReparseGoodreadsPagesJob.jobs
    end
    assert_equal @old.map(&:id), reparsed
  end

  test "enqueues the next batch with the last id only when the batch was full" do
    Services::Books::GoodreadsPages::Reparse.stubs(:call).returns(nil)

    Sidekiq::Testing.fake! do
      Books::Covers::ReparseGoodreadsPagesJob.jobs.clear
      Books::Covers::ReparseGoodreadsPagesJob.new.perform(@old.first.id - 1, 2)

      assert_equal [[@old.last.id, 2]], Books::Covers::ReparseGoodreadsPagesJob.jobs.map { |j| j["args"] }
    end
  end
end
