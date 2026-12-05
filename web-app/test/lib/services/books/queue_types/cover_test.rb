require "test_helper"

module Services
  module Books
    module QueueTypes
      class CoverTest < ActiveSupport::TestCase
        Type = Services::Books::QueueTypes::Cover
        URL = "https://example.com/cover.jpg"
        LEAD = {"goodreads_book_id" => 1, "page_title" => "t", "cover_url" => URL}.freeze

        setup do
          @book = ::Books::Book.create!(title: "Coverless")
          sweep(@book)
        end

        def sweep(book, facts: {"attempts" => []}, reason: "goodreads_no_cover")
          book.enrichments.create!(kind: "books.cover", mode: :sourced, provider: "sweep", outcome: :nothing_to_apply, reason: reason, facts: facts)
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

        def cover(book, width:, source: "amazon")
          image = book.images.build(primary: true, metadata: {"source" => source})
          image.file.attach(io: StringIO.new(bytes(width, width * 3 / 2)), filename: "old.jpg", content_type: "image/jpeg",
            metadata: {"width" => width, "height" => width * 3 / 2, "identified" => true, "analyzed" => true})
          image.save!
          image
        end

        def rank(book, rank) = RankedItem.create!(item: book, ranking_configuration: ::Books::RankingConfiguration.default_primary, rank: rank, score: 1)

        def request_for(book, answer, sources: ["https://example.org/p"])
          ::EnrichmentRequest.create!(enrichable: book, kind: "books.cover", reason: "missing", status: :submitted,
            answer: answer, sources: sources, resolved_by: users(:admin_user))
        end

        def fill(scope) = Services::EnrichmentQueue::Fill.call(kind: "books.cover", scope: scope)

        def priorities(scope = "all")
          Type.candidates(scope: scope).pluck(Arel.sql("books_books.id"), Arel.sql(Type.priority_sql)).to_h
        end

        test "identity" do
          assert_equal ["books.cover", "Book cover", 1, ::Books::Book], [Type.kind, Type.label, Type.version, Type.target_class]
          assert_equal Type, Services::EnrichmentQueue::Registry.fetch("books.cover")
        end

        test "candidates need a sweep row and no usable cover" do
          unswept = ::Books::Book.create!(title: "Never Swept")
          covered = ::Books::Book.create!(title: "Has A Cover")
          sweep(covered)
          cover(covered, width: 400)
          small = ::Books::Book.create!(title: "Small Cover")
          sweep(small)
          cover(small, width: 100)
          hand_picked = ::Books::Book.create!(title: "Hand Picked")
          sweep(hand_picked)
          cover(hand_picked, width: 100, source: "admin")
          ids = Type.candidates(scope: "all").pluck(:id)
          assert_includes ids, @book.id
          assert_includes ids, small.id
          assert_not_includes ids, unswept.id
          assert_not_includes ids, covered.id
          assert_not_includes ids, hand_picked.id
        end

        test "ranked scope keeps only ranked books" do
          other = ::Books::Book.create!(title: "Unranked")
          sweep(other)
          rank(@book, 5)
          assert_equal [@book.id], Type.candidates(scope: "ranked").pluck(:id)
          assert_includes Type.candidates(scope: "all").pluck(:id), other.id
        end

        test "priority puts no-cover before small cover, then rank, then users, a lead first" do
          ranked = ::Books::Book.create!(title: "Ranked")
          sweep(ranked)
          rank(ranked, 7)
          lead_ranked = ::Books::Book.create!(title: "Ranked Lead")
          sweep(lead_ranked, facts: {"attempts" => [], "lead" => LEAD})
          rank(lead_ranked, 7)
          small_ranked = ::Books::Book.create!(title: "Ranked Small")
          sweep(small_ranked)
          cover(small_ranked, width: 100)
          rank(small_ranked, 1)
          popular = ::Books::Book.create!(title: "Popular", user_list_users_count: 500)
          sweep(popular)
          few = ::Books::Book.create!(title: "Few", user_list_users_count: 2)
          sweep(few)

          order = Type.candidates(scope: "all").order(Arel.sql(Type.priority_sql)).pluck(:id)
          assert_equal [lead_ranked.id, ranked.id, popular.id, few.id, @book.id, small_ranked.id], order
        end

        test "priority_for agrees with priority_sql" do
          ranked = ::Books::Book.create!(title: "Ranked")
          sweep(ranked)
          rank(ranked, 7)
          small = ::Books::Book.create!(title: "Small", user_list_users_count: 12)
          sweep(small)
          cover(small, width: 100)
          lead = ::Books::Book.create!(title: "Lead", user_list_users_count: 3)
          sweep(lead, facts: {"attempts" => [], "lead" => LEAD})
          sql = priorities
          [ranked, small, lead, @book].each { |book| assert_equal sql.fetch(book.id), Type.priority_for(book), book.title }
          assert_equal 7 * 2 + 1, Type.priority_for(ranked)
          assert_equal 10_000_000 + (1_000_000 + 999_999 - 12) * 2 + 1, Type.priority_for(small)
          assert_equal (1_000_000 + 999_999 - 3) * 2, Type.priority_for(lead)
        end

        test "the latest sweep row decides the lead" do
          sweep(@book, facts: {"attempts" => [], "lead" => LEAD})
          assert_equal 0, priorities.fetch(@book.id) % 2
          sweep(@book)
          assert_equal 1, priorities.fetch(@book.id) % 2
        end

        test "still_needed? follows the cover" do
          assert Type.still_needed?(@book)
          cover(@book, width: 100)
          assert Type.still_needed?(@book)
          @book.images.destroy_all
          cover(@book, width: 400)
          assert_not Type.still_needed?(@book)
        end

        test "payload carries the book, the page facts, the sweep attempts and the lead" do
          author = ::Books::Author.create!(name: "An Author")
          @book.book_authors.create!(author: author)
          @book.update!(first_published_year: 1999)
          @book.identifiers.create!(identifier_type: :books_work_goodreads_id, value: "42")
          ::Books::GoodreadsPage.create!(goodreads_book_id: 42, outcome: :found, fetched_at: Time.current, title: "Coverless (Other)",
            authors: [{"name" => "An Author", "role" => nil}], cover_url: URL, isbn13: "9781234567897")
          lead = {"goodreads_book_id" => 42, "page_title" => "Coverless (Other)", "cover_url" => URL}
          sweep(@book, facts: {"attempts" => [{"source" => "edition", "outcome" => "refused"}], "lead" => lead}, reason: "title_lead")
          payload = Type.payload(@book)
          assert_equal @book.id, payload["book_id"]
          assert_equal "Coverless", payload["title"]
          assert_equal ["An Author"], payload["authors"]
          assert_equal 1999, payload["first_published_year"]
          assert_includes payload["identifiers"], {"type" => "books_work_goodreads_id", "value" => "42"}
          assert_equal ["Coverless (Other)", URL, "9781234567897"], payload["goodreads_page"].values_at("title", "cover_url", "isbn13")
          assert_match %r{\Ahttps://.+/book/#{@book.slug}\z}, payload["url"]
          assert_equal [{"source" => "edition", "outcome" => "refused"}], payload["attempts"]
          assert_equal lead.merge("goodreads_page_url" => "https://www.goodreads.com/book/show/42"), payload["lead"]
          assert_equal "title_lead", payload["sweep_reason"]
        end

        test "payload carries edition identifiers, language and countries" do
          @book.update!(original_language: languages(:russian))
          @book.countries << ::Books::Country.find_by!(name: "French")
          edition = @book.editions.create!(title: "Coverless", book_binding: :paperback)
          edition.identifiers.create!(identifier_type: :books_edition_isbn13, value: "9781234567897")
          payload = Type.payload(@book)
          assert_equal languages(:russian).name, payload["original_language"]
          assert_equal ["French"], payload["countries"]
          assert_equal [{"edition_id" => edition.id, "binding" => "paperback", "type" => "books_edition_isbn13", "value" => "9781234567897"}],
            payload["edition_identifiers"]
        end

        test "a page the sweep's check rejected offers no cover" do
          @book.identifiers.create!(identifier_type: :books_work_goodreads_id, value: "42")
          ::Books::GoodreadsPage.create!(goodreads_book_id: 42, outcome: :found, fetched_at: Time.current, title: "Other Book", cover_url: URL)
          sweep(@book, facts: {"attempts" => [], "page_check" => "author_mismatch"}, reason: "page_check_failed")
          page = Type.payload(@book)["goodreads_page"]
          assert_not page.key?("cover_url")
          assert_equal ["author_mismatch", "Other Book"], page.values_at("page_check", "title")
        end

        test "a rejected page offers no cover even when an edition cover was applied after it" do
          @book.identifiers.create!(identifier_type: :books_work_goodreads_id, value: "42")
          ::Books::GoodreadsPage.create!(goodreads_book_id: 42, outcome: :found, fetched_at: Time.current, title: "Other Book", cover_url: URL)
          @book.enrichments.create!(kind: "books.cover", mode: :sourced, provider: "sweep", outcome: :applied, reason: "edition",
            facts: {"attempts" => [], "page_check" => "author_mismatch"})
          page = Type.payload(@book)["goodreads_page"]
          assert_not page.key?("cover_url")
          assert_equal "author_mismatch", page["page_check"]
        end

        test "the page described is the first numeric Goodreads id's" do
          @book.identifiers.create!(identifier_type: :books_work_goodreads_id, value: "some-slug")
          @book.identifiers.create!(identifier_type: :books_work_goodreads_id, value: "42")
          @book.identifiers.create!(identifier_type: :books_work_goodreads_id, value: "43")
          ::Books::GoodreadsPage.create!(goodreads_book_id: 42, outcome: :found, fetched_at: 2.days.ago, title: "First")
          ::Books::GoodreadsPage.create!(goodreads_book_id: 43, outcome: :found, fetched_at: 1.day.ago, title: "Second")
          assert_equal "First", Type.payload(@book)["goodreads_page"]["title"]
        end

        test "payload has no lead or page when there are none" do
          payload = Type.payload(@book)
          assert_nil payload["lead"]
          assert_nil payload["goodreads_page"]
        end

        test "answer_schema takes an image with its page, or a duplicate, and nothing else" do
          schema = JSONSchemer.schema(Type.answer_schema)
          assert schema.valid?({"image_url" => URL, "source_page_url" => "https://example.org/p"})
          assert schema.valid?({"duplicate_of_book_id" => 5})
          assert_not schema.valid?({"image_url" => URL})
          assert_not schema.valid?({})
          assert_not schema.valid?({"image_url" => URL, "source_page_url" => "https://example.org/p", "duplicate_of_book_id" => 5})
          assert_not schema.valid?({"duplicate_of_book_id" => 5, "extra" => 1})
          assert_not schema.valid?({"image_url" => "not a uri", "source_page_url" => "https://example.org/p"})
          assert_equal ["answer_schema"], Type.reference.keys
        end

        test "apply attaches the image and writes an agent row" do
          stub_download(bytes(300, 450))
          request = request_for(@book, {"image_url" => URL, "source_page_url" => "https://example.org/p"})
          result = Type.apply(request)
          assert result.success?
          assert_equal "applied", result.data[:outcome]
          row = result.data[:enrichment]
          assert_equal ["books.cover", "agent", "agent", "applied"], [row.kind, row.mode, row.provider, row.outcome]
          assert_equal request.id, row.facts["queue_request_id"]
          image = @book.images.primary.first
          assert_equal ["agent", URL, "https://example.org/p"], image.metadata.values_at("source", "source_url", "source_page_url")
        end

        test "apply on a book that gained a good cover is nothing_to_apply" do
          cover(@book, width: 400)
          ::Services::Books::Covers::SafeDownload.expects(:call).never
          result = Type.apply(request_for(@book, {"image_url" => URL, "source_page_url" => "https://example.org/p"}))
          assert result.success?
          assert_equal "nothing_to_apply", result.data[:outcome]
          assert_equal "nothing_to_apply", result.data[:enrichment].outcome
        end

        test "apply fails with the reason when the image is refused" do
          stub_download(bytes(60, 40))
          result = Type.apply(request_for(@book, {"image_url" => URL, "source_page_url" => "https://example.org/p"}))
          assert_not result.success?
          assert_equal ["too_small"], result.errors
          assert_empty @book.images
        end

        test "apply fails when the download fails" do
          ::Services::Books::Covers::SafeDownload.stubs(:call).raises(::Services::Books::Covers::SafeDownload::Error.new("download_failed"))
          result = Type.apply(request_for(@book, {"image_url" => URL, "source_page_url" => "https://example.org/p"}))
          assert_not result.success?
          assert_equal ["download_failed"], result.errors
        end

        test "apply flags a duplicate and closes with nothing_to_apply" do
          other = ::Books::Book.create!(title: "Coverless, Under Another Title")
          request = request_for(@book, {"duplicate_of_book_id" => other.id})
          result = nil
          assert_difference -> { DuplicateCandidate.pending.count }, 1 do
            result = Type.apply(request)
          end
          assert result.success?
          assert_equal "nothing_to_apply", result.data[:outcome]
          row = result.data[:enrichment]
          assert_equal ["agent", "agent", "duplicate"], [row.mode, row.provider, row.reason]
          candidate = DuplicateCandidate.last
          assert_equal ["Books::Book", [@book.id, other.id].min, [@book.id, other.id].max, "agent"],
            [candidate.item_type, candidate.item_a_id, candidate.item_b_id, candidate.source]
          assert_equal request.id, candidate.evidence["queue_request_id"]
        end

        test "apply rejects a duplicate that is missing or the book itself" do
          [0, @book.id].each do |id|
            assert_no_difference -> { DuplicateCandidate.count } do
              result = Type.apply(request_for(@book, {"duplicate_of_book_id" => id}))
              assert_not result.success?
            end
            ::EnrichmentRequest.where(enrichable: @book).delete_all
          end
        end

        test "fill over two books creates two requests at their priorities" do
          second = ::Books::Book.create!(title: "Second")
          sweep(second)
          result = fill("all")
          assert result.success?
          assert_equal 2, ::EnrichmentRequest.where(kind: "books.cover").count
          assert_equal priorities.fetch(second.id), ::EnrichmentRequest.find_by!(kind: "books.cover", enrichable: second).priority
        end
      end
    end
  end
end
