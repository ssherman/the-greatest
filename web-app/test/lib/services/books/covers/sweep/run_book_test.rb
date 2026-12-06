require "test_helper"

module Services
  module Books
    module Covers
      module Sweep
        class RunBookTest < ActiveSupport::TestCase
          URL = "https://example.com/gr-cover.jpg"
          GR_ID = 168668

          setup do
            @book = ::Books::Book.create!(title: "Catch-22")
            @book.authors << ::Books::Author.create!(name: "Joseph Heller")
          end

          def bytes(width, height) = Vips::Image.black(width, height).write_to_buffer(".jpg")

          def stub_download(data, url: URL)
            file = Tempfile.new("cover")
            file.binmode
            file.write(data)
            file.rewind
            file.define_singleton_method(:content_type) { "image/jpeg" }
            file.define_singleton_method(:original_filename) { "cover.jpg" }
            ::Services::Books::Covers::SafeDownload.stubs(:call).with(url).returns(file)
          end

          def goodreads_id!(value = GR_ID.to_s)
            @book.identifiers.create!(identifier_type: :books_work_goodreads_id, value: value)
          end

          def page!(id = GR_ID, title: "Catch-22", cover_url: URL, outcome: :found, html: true, source: :fetched,
            version: ::Books::Goodreads::BookPage::VERSION, series: [], authors: [{"name" => "Joseph Heller", "role" => "Author", "primary" => true}])
            record = ::Books::GoodreadsPage.create!(goodreads_book_id: id, outcome: outcome, fetched_at: Time.current, source: source,
              parser_version: version, title: title, authors: authors, cover_url: cover_url, series: series)
            record.html.attach(io: StringIO.new(Zlib.gzip("<html></html>")), filename: "p.html.gz", content_type: "application/gzip", identify: false) if html
            record
          end

          def edition_image!(width)
            edition = @book.editions.create!(title: "ed", book_binding: :paperback, language: languages(:english), metadata: {})
            image = edition.images.build(primary: true, metadata: {"source" => "amazon"})
            image.file.attach(io: StringIO.new(bytes(width, width * 3 / 2)), filename: "e.jpg", content_type: "image/jpeg",
              metadata: {"width" => width, "height" => width * 3 / 2, "identified" => true, "analyzed" => true})
            image.save!
            edition
          end

          def sweep_rows = @book.enrichments.where(kind: "books.cover", provider: "sweep")

          def run_book(**) = RunBook.call(book: @book, **)

          test "an edition cover is used first and the row lists the attempt" do
            edition = edition_image!(300)
            goodreads_id!
            ::Books::GoodreadsPage.expects(:find_by).never

            result = run_book

            assert_equal [:done, "edition"], [result.data[:status], sweep_rows.sole.reason]
            row = sweep_rows.sole
            assert_equal ["applied", "sourced"], [row.outcome, row.mode]
            assert_equal edition.id, row.facts["attempts"].first["edition_id"]
            assert_equal "edition", @book.images.primary.first.metadata["source"]
            assert_equal row, result.data[:enrichment]
          end

          test "a found page with a cover_url that passes the check attaches it with source goodreads" do
            goodreads_id!
            page!
            stub_download(bytes(300, 450))

            result = run_book

            assert_equal [:done, GR_ID], [result.data[:status], result.data[:goodreads_book_id]]
            assert_equal ["applied", "goodreads"], [sweep_rows.sole.outcome, sweep_rows.sole.reason]
            cover = @book.images.primary.first
            assert_equal ["goodreads", URL], [cover.metadata["source"], cover.metadata["source_url"]]
            assert_equal [{"source" => "goodreads", "url" => URL, "outcome" => "applied", "reason" => nil}], sweep_rows.sole.facts["attempts"]
          end

          test "a title-only failure attaches nothing and keeps the page as a lead" do
            goodreads_id!
            page!(title: "A Totally Different Novel")
            ::Services::Books::Covers::SafeDownload.expects(:call).never

            result = run_book

            assert_equal :done, result.data[:status]
            row = sweep_rows.sole
            assert_equal ["nothing_to_apply", "title_lead"], [row.outcome, row.reason]
            assert_equal({"goodreads_book_id" => GR_ID, "page_title" => "A Totally Different Novel", "cover_url" => URL}, row.facts["lead"])
            assert_equal 0, @book.images.count
          end

          test "an author failure is a page_check_failed with no lead" do
            goodreads_id!
            page!(authors: [{"name" => "Somebody Unrelated", "role" => "Author", "primary" => true}])
            ::Services::Books::Covers::SafeDownload.expects(:call).never

            run_book

            row = sweep_rows.sole
            assert_equal ["nothing_to_apply", "page_check_failed"], [row.outcome, row.reason]
            assert_equal "author_mismatch", row.facts["page_check"]
            assert_not row.facts.key?("lead")
          end

          test "a title mismatch on a page that is also an omnibus is not a lead" do
            goodreads_id!
            page!(title: "A Totally Different Novel", series: [{"name" => "S", "position" => "1-3"}])
            ::Services::Books::Covers::SafeDownload.expects(:call).never

            run_book

            row = sweep_rows.sole
            assert_equal ["page_check_failed", "set"], [row.reason, row.facts["page_check"]]
            assert_not row.facts.key?("lead")
          end

          test "a title mismatch with a set word in the title is not a lead" do
            goodreads_id!
            page!(title: "Another Story Box Set")

            run_book

            row = sweep_rows.sole
            assert_equal "page_check_failed", row.reason
            assert_not row.facts.key?("lead")
          end

          test "no Goodreads id identifier is no_goodreads_id" do
            run_book

            assert_equal ["nothing_to_apply", "no_goodreads_id"], [sweep_rows.sole.outcome, sweep_rows.sole.reason]
          end

          test "a Goodreads id that is not a number is no_goodreads_id and does not raise" do
            goodreads_id!("abc")
            goodreads_id!("32076670-ball-lightning")

            result = run_book

            assert_equal :done, result.data[:status]
            assert_equal "no_goodreads_id", sweep_rows.sole.reason
          end

          test "a zero-padded id is read as decimal" do
            goodreads_id!("0012")
            page!(12)
            stub_download(bytes(300, 450))

            assert_equal 12, run_book.data[:goodreads_book_id]
          end

          test "a numeric id is used even when a junk id comes first" do
            goodreads_id!("abc")
            goodreads_id!
            page!
            stub_download(bytes(300, 450))

            assert_equal GR_ID, run_book.data[:goodreads_book_id]
          end

          test "a missing page row needs a fetch and writes nothing" do
            goodreads_id!

            result = run_book

            assert_equal [:needs_fetch, GR_ID, nil], result.data.values_at(:status, :goodreads_book_id, :enrichment)
            assert_equal 0, sweep_rows.count
          end

          test "a legacy page row with no HTML needs a fetch" do
            goodreads_id!
            page!(source: :legacy, html: false, cover_url: nil)

            assert_equal :needs_fetch, run_book.data[:status]
            assert_equal 0, sweep_rows.count
          end

          test "after a fetch a missing or legacy page is goodreads_no_cover" do
            goodreads_id!
            assert_equal :done, run_book(fetched: true).data[:status]
            assert_equal "goodreads_no_cover", sweep_rows.sole.reason
          end

          test "after a fetch a legacy page with no cover is goodreads_no_cover" do
            goodreads_id!
            page!(source: :legacy, html: false, cover_url: nil)

            run_book(fetched: true)

            assert_equal "goodreads_no_cover", sweep_rows.sole.reason
          end

          test "a blocked page row needs a fetch, and is no_cover once fetched" do
            goodreads_id!
            page!(outcome: :blocked, cover_url: nil)

            assert_equal :needs_fetch, run_book.data[:status]
            run_book(fetched: true)
            assert_equal "goodreads_no_cover", sweep_rows.sole.reason
          end

          test "a not_found page is goodreads_no_cover without a fetch" do
            goodreads_id!
            page!(outcome: :not_found, cover_url: nil, html: false)

            assert_equal :done, run_book.data[:status]
            assert_equal "goodreads_no_cover", sweep_rows.sole.reason
          end

          test "a found page with HTML and no cover_url is goodreads_no_cover without a fetch" do
            goodreads_id!
            page!(cover_url: nil)

            assert_equal :done, run_book.data[:status]
            assert_equal "goodreads_no_cover", sweep_rows.sole.reason
          end

          test "a page stored by an older parser is re-read before its cover_url is used" do
            goodreads_id!
            stale = page!(cover_url: nil, version: ::Books::Goodreads::BookPage::VERSION - 1)
            GoodreadsPages::Reparse.expects(:call).once.with { |page:|
              stale.update!(cover_url: URL, parser_version: ::Books::Goodreads::BookPage::VERSION)
              page == stale
            }.returns(stale)
            stub_download(bytes(300, 450))

            run_book

            assert_equal "goodreads", sweep_rows.sole.reason
          end

          test "a stale page that still has no cover_url after the re-read needs a fetch" do
            goodreads_id!
            stale = page!(cover_url: nil, version: ::Books::Goodreads::BookPage::VERSION - 1)
            GoodreadsPages::Reparse.expects(:call).with(page: stale).returns(stale)

            assert_equal :needs_fetch, run_book.data[:status]
          end

          test "a cover refused by the size floor is all_refused" do
            goodreads_id!
            page!
            stub_download(bytes(60, 40))

            run_book

            assert_equal ["nothing_to_apply", "all_refused"], [sweep_rows.sole.outcome, sweep_rows.sole.reason]
            assert_equal 0, @book.images.count
          end

          test "a download failure is nothing_to_apply with reason download_failed, never a failed row" do
            goodreads_id!
            page!
            ::Services::Books::Covers::SafeDownload.stubs(:call).raises(::Services::Books::Covers::SafeDownload::Error.new("download_failed"))

            result = run_book

            row = sweep_rows.sole
            assert_equal ["nothing_to_apply", "download_failed"], [row.outcome, row.reason]
            assert_equal "download_failed", row.error
            assert_equal URL, row.facts["attempts"].last["url"]
            assert_equal "failed", row.facts["attempts"].last["outcome"]
            assert result.success?
          end

          test "a small edition cover does not stop the run: a larger Goodreads cover replaces it" do
            edition_image!(120)
            goodreads_id!
            page!
            stub_download(bytes(400, 600))

            result = run_book

            assert_equal :done, result.data[:status]
            row = sweep_rows.sole
            assert_equal ["applied", "goodreads"], [row.outcome, row.reason]
            assert_equal ["edition", "goodreads"], row.facts["attempts"].map { |a| a["source"] || "edition" }
            assert_equal [["goodreads", 400]], @book.images.map { |i| [i.metadata["source"], i.file.blob.metadata["width"]] }
          end

          test "a small edition cover with no held page needs a fetch, writes no row and keeps the cover" do
            edition_image!(120)
            goodreads_id!

            result = run_book

            assert_equal :needs_fetch, result.data[:status]
            assert_equal 0, sweep_rows.count
            assert_equal [["edition", 120]], @book.images.map { |i| [i.metadata["source"], i.file.blob.metadata["width"]] }
          end

          test "a small edition cover that Goodreads cannot improve still ends applied" do
            edition_image!(120)
            goodreads_id!
            page!(cover_url: nil)

            run_book

            assert_equal ["applied", "edition"], [sweep_rows.sole.outcome, sweep_rows.sole.reason]
          end

          test "a small edition cover applied and then a failed Goodreads download ends applied with reason download_failed" do
            edition_image!(120)
            goodreads_id!
            page!
            ::Services::Books::Covers::SafeDownload.stubs(:call).raises(::Services::Books::Covers::SafeDownload::Error.new("download_failed"))

            run_book

            row = sweep_rows.sole
            assert_equal ["applied", "download_failed"], [row.outcome, row.reason]
          end

          test "with fetched: true it never answers needs_fetch" do
            goodreads_id!

            result = run_book(fetched: true)

            assert_equal :done, result.data[:status]
            assert_equal "goodreads_no_cover", sweep_rows.sole.reason
          end

          test "needs_fetch carries what the edition walk did, as plain JSON" do
            edition_image!(120)
            goodreads_id!

            prior = run_book.data[:prior]

            assert_equal [true, "edition"], [prior["applied"], prior["applied_reason"]]
            assert_equal 1, prior["attempts"].size
            assert_equal prior, JSON.parse(prior.to_json)
          end

          test "needs_fetch with no edition apply carries applied false" do
            goodreads_id!

            prior = run_book.data[:prior]

            assert_equal [false, nil, []], [prior["applied"], prior["applied_reason"], prior["attempts"]]
          end

          test "a prior skips the edition walk and seeds the row with its attempts and apply" do
            edition_image!(120)
            goodreads_id!
            page!
            ::Services::Books::Covers::SafeDownload.stubs(:call).raises(::Services::Books::Covers::SafeDownload::Error.new("download_failed"))
            EditionCover.expects(:call).never
            prior = {"attempts" => [{"source" => "amazon_edition", "url" => "https://example.com/e.jpg", "outcome" => "applied", "reason" => nil}],
                     "applied" => true, "applied_reason" => "edition"}

            run_book(fetched: true, prior: prior)

            row = sweep_rows.sole
            assert_equal ["applied", "download_failed"], [row.outcome, row.reason]
            assert_equal ["amazon_edition", "goodreads"], row.facts["attempts"].map { |a| a["source"] }
          end

          test "each finished book gets exactly one sweep row" do
            goodreads_id!
            page!
            stub_download(bytes(300, 450))

            run_book

            assert_equal 1, sweep_rows.count
          end
        end
      end
    end
  end
end
