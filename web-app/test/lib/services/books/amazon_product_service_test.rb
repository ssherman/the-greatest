# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    class AmazonProductServiceTest < ActiveSupport::TestCase
      def setup
        @book = books_books(:war_and_peace)
      end

      test "fails when the book title is blank" do
        @book.title = ""

        result = AmazonProductService.call(book: @book)

        refute result[:success]
        assert_equal "Book title required", result[:error]
      end

      test "fails when the book has no authors" do
        @book.stubs(:authors).returns([])

        result = AmazonProductService.call(book: @book)

        refute result[:success]
        assert_equal "Book must have at least one author", result[:error]
      end

      test "fails loudly when the Amazon API errors" do
        ::Services::Amazon::Client.stubs(:search_items)
          .raises(::Services::Amazon::Client::Error, "Amazon API credentials not configured (AMAZON_PRODUCT_API_CRED_ID is missing)")

        result = AmazonProductService.call(book: @book)

        refute result[:success]
        assert_match(/Amazon API search failed/, result[:error])
      end

      test "the second search pass targets the Audible browse node" do
        captured = []
        ::Services::Amazon::Client.stubs(:search_items).with { |**kwargs|
          captured << kwargs
          true
        }.returns([])

        AmazonProductService.call(book: @book)

        assert_equal 2, captured.size
        assert_nil captured.first[:browse_node_id]
        assert_equal "18145289011", captured.last[:browse_node_id]
      end

      test "a Goodreads ISBN is searched first, ahead of the keyword sets" do
        @book.identifiers.where(identifier_type: :books_work_isbn13).delete_all
        @book.identifiers.create!(identifier_type: :books_work_isbn13, value: "9780140447934", source: :goodreads)
        captured = capture_searches

        AmazonProductService.call(book: @book)

        assert_equal 3, captured.size
        assert_equal({keywords: "9780140447934", search_index: "Books"}, captured.first.slice(:keywords, :search_index))
        assert_nil captured.first[:browse_node_id]
        assert_nil captured.second[:keywords][/9780140447934/]
      end

      test "with an Open Library and a Goodreads ISBN the higher trust rank is searched" do
        @book.identifiers.where(identifier_type: :books_work_isbn13).delete_all
        @book.identifiers.create!(identifier_type: :books_work_isbn13, value: "9780140447934", source: :goodreads)
        @book.identifiers.create!(identifier_type: :books_work_isbn13, value: "9781400079988", source: :open_library)
        captured = capture_searches

        AmazonProductService.call(book: @book)

        assert_equal 3, captured.size
        assert_equal "9781400079988", captured.first[:keywords]
      end

      test "a legacy ISBN alone adds no ISBN search" do
        @book.identifiers.where(identifier_type: :books_work_isbn13).delete_all
        @book.identifiers.create!(identifier_type: :books_work_isbn13, value: "9780140447934", source: :legacy)
        captured = capture_searches

        AmazonProductService.call(book: @book)

        assert_equal 2, captured.size
        assert_nil captured.first[:keywords][/9780140447934/]
      end

      test "keywords combine the title and the author names" do
        captured = []
        ::Services::Amazon::Client.stubs(:search_items).with { |**kwargs|
          captured << kwargs
          true
        }.returns([])

        AmazonProductService.call(book: @book)

        assert_includes captured.first[:keywords], "War and Peace"
        assert_includes captured.first[:keywords], "Leo Tolstoy"
      end

      test "de-duplicates the same ASIN across both search passes" do
        # Both passes return the same product. The AI task must see it once.
        ::Services::Amazon::Client.stubs(:search_items).returns([amazon_product])

        captured = nil
        ::Services::Ai::Tasks::Books::AmazonBookMatchTask.stubs(:new).with { |**kwargs|
          captured = kwargs[:search_results]
          true
        }.returns(stub(call: stub(success?: true, data: {matching_results: []})))

        AmazonProductService.call(book: @book)

        assert_equal 1, captured.size
        assert_equal "1400079985", captured.first["asin"]
      end

      test "creates an edition and hangs the buy link off it" do
        ::Services::Amazon::Client.stubs(:search_items).returns([amazon_product])
        stub_ai_match
        stub_image

        result = AmazonProductService.call(book: @book)

        assert result[:success]
        edition = ::Books::Edition.joins(:identifiers)
          .where(identifiers: {identifier_type: Identifier.identifier_types[:books_edition_asin], value: "1400079985"})
          .first
        assert edition

        link = edition.external_links.find_by(source: :amazon)
        assert link
        assert_equal "https://amazon.com/dp/1400079985", link.url
        assert_equal "product_link", link.link_category
      end

      test "gives the book a cover when it has none" do
        @book.images.destroy_all
        ::Services::Amazon::Client.stubs(:search_items).returns([amazon_product])
        stub_ai_match
        stub_image

        AmazonProductService.call(book: @book)

        assert @book.reload.images.where(primary: true).exists?
      end

      test "leaves an existing book cover alone" do
        @book.images.create!(primary: true) do |image|
          image.file.attach(io: StringIO.new("existing"), filename: "existing.jpg", content_type: "image/jpeg")
        end
        ::Services::Amazon::Client.stubs(:search_items).returns([amazon_product])
        stub_ai_match
        stub_image

        AmazonProductService.call(book: @book)

        assert_equal 1, @book.reload.images.where(primary: true).count
      end

      test "the book cover goes through the floor" do
        @book.images.destroy_all
        ::Services::Amazon::Client.stubs(:search_items).returns([amazon_product])
        stub_ai_match
        stub_image(body: Vips::Image.black(60, 40).write_to_buffer(".gif"))

        result = AmazonProductService.call(book: @book)

        assert result[:success]
        assert_equal 0, @book.reload.images.count
      end

      test "an edition cover is attached with source amazon_edition" do
        @book.images.destroy_all
        ::Services::Amazon::Client.stubs(:search_items).returns([amazon_product])
        stub_ai_match
        stub_image

        AmazonProductService.call(book: @book)

        edition = ::Books::Edition.joins(:identifiers)
          .where(identifiers: {identifier_type: Identifier.identifier_types[:books_edition_asin], value: "1400079985"}).first
        assert_equal "amazon_edition", edition.images.primary.first.metadata["source"]
      end

      test "the book cover falls back to an ebook edition when no physical edition has one" do
        @book.images.destroy_all
        paperback = amazon_product.deep_merge("browseNodeInfo" => {"websiteSalesRank" => {"salesRank" => 1}})
        paperback.delete("images")
        ebook = ebook_product("0140449175", "https://images.amazon.com/ebook.jpg", 900)
        ::Services::Amazon::Client.stubs(:search_items).returns([paperback, ebook])
        stub_ai_match_for(%w[1400079985 0140449175])
        stub_image("https://images.amazon.com/ebook.jpg")

        AmazonProductService.call(book: @book)

        image = @book.reload.images.primary.first
        assert_equal ["amazon", "https://images.amazon.com/ebook.jpg"], image.metadata.values_at("source", "source_url")
      end

      test "fallback follows the binding order" do
        @book.images.destroy_all
        audiobook = amazon_product.deep_merge(
          "asin" => "0140449176",
          "itemInfo" => {"classifications" => {"binding" => {"displayValue" => "Audible Audiobook"}}},
          "browseNodeInfo" => {"websiteSalesRank" => {"salesRank" => 1}},
          "images" => {"primary" => {"large" => {"url" => "https://images.amazon.com/audio.jpg"}}}
        )
        ebook = ebook_product("0140449175", "https://images.amazon.com/ebook.jpg", 900)
        ::Services::Amazon::Client.stubs(:search_items).returns([audiobook, ebook])
        stub_ai_match_for(%w[0140449176 0140449175])
        stub_image("https://images.amazon.com/audio.jpg")
        stub_image("https://images.amazon.com/ebook.jpg")

        AmazonProductService.call(book: @book)

        assert_equal "https://images.amazon.com/ebook.jpg", @book.reload.images.primary.first.metadata["source_url"]
      end

      test "a small existing book cover is upgraded by a bigger Amazon cover" do
        @book.images.destroy_all
        old = @book.images.build(primary: true, metadata: {"source" => "goodreads"})
        old.file.attach(io: StringIO.new(jpeg(120, 180)), filename: "old.jpg", content_type: "image/jpeg",
          metadata: {"width" => 120, "height" => 180, "identified" => true, "analyzed" => true})
        old.save!
        ::Services::Amazon::Client.stubs(:search_items).returns([amazon_product])
        stub_ai_match
        stub_image

        AmazonProductService.call(book: @book)

        assert_not Image.exists?(old.id)
        assert_equal 500, @book.reload.images.primary.first.file.blob.metadata["width"]
      end

      test "creates no book level amazon ExternalLink, only a BuyLink" do
        ::Services::Amazon::Client.stubs(:search_items).returns([amazon_product])
        stub_ai_match
        stub_image

        AmazonProductService.call(book: @book)

        assert_nil @book.external_links.find_by(source: :amazon)
        assert_equal "1400079985", @book.buy_links.find_by(store: :amazon).code
      end

      test "an audiobook only match leaves the amazon buy link unavailable" do
        audiobook = amazon_product.deep_merge(
          "itemInfo" => {"classifications" => {"binding" => {"displayValue" => "Audible Audiobook"}}}
        )
        ::Services::Amazon::Client.stubs(:search_items).returns([audiobook])
        stub_ai_match
        stub_image

        AmazonProductService.call(book: @book)

        assert_nil @book.external_links.find_by(source: :amazon)
        assert @book.buy_links.find_by(store: :amazon).unavailable?
      end

      test "surfaces AI failures" do
        ::Services::Amazon::Client.stubs(:search_items).returns([amazon_product])
        ai_result = stub(success?: false, error: "AI processing failed", data: nil)
        ::Services::Ai::Tasks::Books::AmazonBookMatchTask.any_instance.stubs(:call).returns(ai_result)

        result = AmazonProductService.call(book: @book)

        refute result[:success]
        assert_equal "AI validation failed: AI processing failed", result[:error]
      end

      # A rank-winning edition with no cover must not leave the book coverless
      # when a lower-ranked physical edition has one.
      test "takes the book cover from a lower ranked physical edition when the best has none" do
        @book.images.destroy_all
        coverless = amazon_product.deep_merge("browseNodeInfo" => {"websiteSalesRank" => {"salesRank" => 1}})
        coverless.delete("images")
        withcover = amazon_product.deep_merge(
          "asin" => "0140449175",
          "detailPageURL" => "https://amazon.com/dp/0140449175",
          "browseNodeInfo" => {"websiteSalesRank" => {"salesRank" => 900}},
          "images" => {"primary" => {"large" => {"url" => "https://images.amazon.com/fallback.jpg"}}}
        )
        ::Services::Amazon::Client.stubs(:search_items).returns([coverless, withcover])
        stub_ai_match_for(%w[1400079985 0140449175])
        stub_image("https://images.amazon.com/fallback.jpg")

        AmazonProductService.call(book: @book)

        # Two real downloads of the same URL are expected here: persist_match
        # attaches it to the withcover edition's own cover, then
        # attach_book_cover attaches it again to the book's.
        assert_requested :get, "https://images.amazon.com/fallback.jpg", times: 2
        assert @book.reload.images.where(primary: true).exists?
      end

      # One unusable product must not cost the book its other matches.
      test "skips a product that fails to persist and keeps the rest" do
        second = amazon_product.deep_merge(
          "asin" => "0140449175",
          "detailPageURL" => "https://amazon.com/dp/0140449175"
        )
        ::Services::Amazon::Client.stubs(:search_items).returns([amazon_product, second])
        stub_ai_match_for(%w[1400079985 0140449175])
        stub_image

        ::Services::Books::AmazonEditionUpserter
          .stubs(:call)
          .with(has_entries(product: has_entries("asin" => "1400079985")))
          .raises(ActiveRecord::RecordInvalid.new(::Books::Edition.new))
        ::Services::Books::AmazonEditionUpserter
          .stubs(:call)
          .with(has_entries(product: has_entries("asin" => "0140449175")))
          .returns(::Services::Books::AmazonEditionUpserter::Result.new(
            edition: @book.editions.create!(edition_type: :standard, book_binding: :paperback, popularity: 10),
            created: true
          ))

        result = AmazonProductService.call(book: @book)

        assert result[:success]
        # "products" counts every AI-validated match (2); "links created" counts
        # only the ones that actually persisted (1) -- the raising ASIN is
        # skipped, not silently dropped from the count.
        assert_match(/2 products, 1 links created/, result[:data])
      end

      test "a re-run with a better ranked edition re-points the amazon buy link and adds no book level ExternalLink" do
        ::Services::Amazon::Client.stubs(:search_items).returns([amazon_product])
        stub_ai_match
        stub_image
        AmazonProductService.call(book: @book)
        assert_equal "1400079985", @book.buy_links.find_by(store: :amazon).code

        better_ranked = amazon_product.deep_merge(
          "asin" => "0140449175",
          "detailPageURL" => "https://amazon.com/dp/0140449175",
          "browseNodeInfo" => {"websiteSalesRank" => {"salesRank" => 1}}
        )
        ::Services::Amazon::Client.stubs(:search_items).returns([amazon_product, better_ranked])
        stub_ai_match_for(%w[1400079985 0140449175])

        assert_no_difference -> { @book.buy_links.count } do
          AmazonProductService.call(book: @book)
        end

        assert_equal "0140449175", @book.buy_links.find_by(store: :amazon).code
        assert_nil @book.external_links.find_by(source: :amazon)
      end

      test "syncs buy links with the ids of the editions persisted this run" do
        ::Services::Amazon::Client.stubs(:search_items).returns([amazon_product])
        stub_ai_match
        stub_image

        ::Services::Books::BuyLinks::Sync.expects(:call).with do |book:, fresh_edition_ids:|
          edition = ::Books::Edition.joins(:identifiers).find_by(identifiers: {value: "1400079985"})
          book == @book && fresh_edition_ids == [edition.id]
        end.returns(sync_ok)

        assert AmazonProductService.call(book: @book)[:success]
      end

      test "syncs buy links with no fresh editions when no products are found" do
        ::Services::Amazon::Client.stubs(:search_items).returns([])

        ::Services::Books::BuyLinks::Sync.expects(:call).with(book: @book, fresh_edition_ids: []).returns(sync_ok)

        result = AmazonProductService.call(book: @book)

        assert result[:success]
        assert_equal "No products found", result[:data]
      end

      test "syncs buy links when no product matches" do
        ::Services::Amazon::Client.stubs(:search_items).returns([amazon_product])
        stub_ai_match_for([])

        ::Services::Books::BuyLinks::Sync.expects(:call).with(book: @book, fresh_edition_ids: []).returns(sync_ok)

        assert AmazonProductService.call(book: @book)[:success]
      end

      test "does not sync buy links after an Amazon API failure" do
        ::Services::Amazon::Client.stubs(:search_items).raises(::Services::Amazon::Client::Error, "down")

        ::Services::Books::BuyLinks::Sync.expects(:call).never

        refute AmazonProductService.call(book: @book)[:success]
      end

      test "a failing buy link sync fails the run" do
        ::Services::Amazon::Client.stubs(:search_items).returns([])
        ::Services::Books::BuyLinks::Sync.stubs(:call).returns(
          ::Services::Books::BuyLinks::Sync::Result.new(success?: false, data: nil, errors: ["boom"])
        )

        result = AmazonProductService.call(book: @book)

        refute result[:success]
        assert_match(/Buy link sync failed: boom/, result[:error])
      end

      test "returns a locked result and does nothing when another process holds the book's lock" do
        AmazonProductService.any_instance.stubs(:acquire_lock).returns(false)
        ::Services::Amazon::Client.expects(:search_items).never
        ::Services::Books::BuyLinks::Sync.expects(:call).never

        result = AmazonProductService.call(book: @book)

        assert_equal({success: false, locked: true, error: "Book #{@book.id} is already being enriched"}, result)
      end

      test "releases the lock after a run, even one that fails" do
        ::Services::Amazon::Client.stubs(:search_items).raises(::Services::Amazon::Client::Error, "down")
        AmazonProductService.any_instance.stubs(:acquire_lock).returns(true)
        AmazonProductService.any_instance.expects(:release_lock).once

        AmazonProductService.call(book: @book)
      end

      test "the advisory lock is taken on the book's key and release frees it" do
        service = AmazonProductService.new(@book)
        connection = ::Books::Book.lease_connection
        held = "SELECT count(*) FROM pg_locks WHERE locktype = 'advisory' AND classid = #{AmazonProductService::LOCK_NAMESPACE} AND objid = #{@book.id} AND pid = pg_backend_pid()"

        assert service.send(:acquire_lock, connection)
        assert_equal 1, connection.uncached { connection.select_value(held) }

        service.send(:release_lock, connection)
        assert_equal 0, connection.uncached { connection.select_value(held) }
      end

      test "a product whose own ASIN the book rejects is skipped: no edition, link or image" do
        ::Books::IdentifierRejection.create!(
          book: @book, family: :isbn, value: "9781400079988",
          note: "x", rejected_by: users(:admin_user), removed_rows: []
        )
        ::Services::Amazon::Client.stubs(:search_items).returns([amazon_product])
        stub_ai_match
        stub_image
        ::Services::Books::AmazonEditionUpserter.expects(:call).never

        assert_no_difference ["::Books::Edition.count", "ExternalLink.count", "Image.count"] do
          AmazonProductService.call(book: @book)
        end
      end

      test "a rejected ISBN does not stop the edition or the other book identifiers" do
        ::Books::IdentifierRejection.create!(
          book: @book, family: :isbn, value: "9781400079988",
          note: "x", rejected_by: users(:admin_user), removed_rows: []
        )
        product = with_identifiers.merge("asin" => "B000TEST01", "detailPageURL" => "https://amazon.com/dp/B000TEST01")
        ::Services::Amazon::Client.stubs(:search_items).returns([product])
        stub_ai_match_for(["B000TEST01"])
        stub_image

        result = AmazonProductService.call(book: @book)

        assert result[:success]
        edition = ::Books::Edition.joins(:identifiers)
          .where(identifiers: {identifier_type: Identifier.identifier_types[:books_edition_asin], value: "B000TEST01"}).first
        assert edition
        assert @book.identifiers.exists?(identifier_type: :books_work_asin, value: "B000TEST01")
        refute @book.identifiers.exists?(identifier_type: :books_work_isbn13, value: "9781400079988")
        refute edition.identifiers.exists?(value: "9781400079988")
      end

      test "an AI-accepted box set writes no edition, link or cover" do
        boxed = amazon_product.deep_merge("itemInfo" => {"title" => {"displayValue" => "War and Peace (Boxed Set)"}})
        ::Services::Amazon::Client.stubs(:search_items).returns([boxed])
        stub_ai_match
        stub_image

        assert_no_difference ["::Books::Edition.count", "ExternalLink.count", "Image.count"] do
          AmazonProductService.call(book: @book)
        end
      end

      test "a single-book series marker still becomes an edition" do
        marker = amazon_product.deep_merge("itemInfo" => {"title" => {"displayValue" => "War and Peace (Tolstoy Trilogy, Book 1)"}})
        ::Services::Amazon::Client.stubs(:search_items).returns([marker])
        stub_ai_match
        stub_image

        assert_difference "::Books::Edition.count", 1 do
          AmazonProductService.call(book: @book)
        end
      end

      test "a single-book series marker creates its edition and writes the book-level identifiers" do
        marker = with_identifiers.deep_merge("itemInfo" => {"title" => {"displayValue" => "War and Peace (Tolstoy Trilogy, Book 1)"}})
        ::Services::Amazon::Client.stubs(:search_items).returns([marker])
        stub_ai_match
        stub_image

        assert_difference "::Books::Edition.count", 1 do
          AmazonProductService.call(book: @book)
        end
        assert @book.identifiers.exists?(identifier_type: :books_work_isbn13, value: "9781400079988", source: :amazon)
      end

      test "an exact match also writes its identifiers to the book" do
        ::Services::Amazon::Client.stubs(:search_items).returns([with_identifiers])
        stub_ai_match
        stub_image

        AmazonProductService.call(book: @book)

        assert @book.identifiers.exists?(identifier_type: :books_work_isbn13, value: "9781400079988", source: :amazon)
        assert @book.identifiers.exists?(identifier_type: :books_work_asin, value: "1400079985", source: :amazon)
      end

      test "an accepted product that is not exactly the book still becomes an edition but writes no book identifiers" do
        no_author = with_identifiers.deep_merge("itemInfo" => {"byLineInfo" => {"contributors" => []}})
        ::Services::Amazon::Client.stubs(:search_items).returns([no_author])
        stub_ai_match
        stub_image

        assert_difference "::Books::Edition.count", 1 do
          AmazonProductService.call(book: @book)
        end
        refute @book.identifiers.exists?(source: :amazon)
      end

      test "a failure writing book identifiers is reported but the run still succeeds" do
        ::Services::Amazon::Client.stubs(:search_items).returns([with_identifiers])
        stub_ai_match
        stub_image
        ::Services::Books::AmazonBookIdentifiers.stubs(:call).raises(StandardError, "boom")

        result = AmazonProductService.call(book: @book)

        assert result[:success]
        assert_equal 1, @book.editions.joins(:identifiers).where(identifiers: {value: "1400079985"}).count
        assert(result[:errors].any? { |e| e.include?("boom") })
      end

      private

      def capture_searches
        captured = []
        ::Services::Amazon::Client.stubs(:search_items).with { |**kwargs|
          captured << kwargs
          true
        }.returns([])
        captured
      end

      def with_identifiers
        amazon_product.deep_merge("itemInfo" => {
          "externalIds" => {"isbns" => {"displayValues" => ["9781400079988"]}},
          "byLineInfo" => {"contributors" => [{"name" => "Leo Tolstoy", "role" => "Author"}]}
        })
      end

      def amazon_product
        {
          "asin" => "1400079985",
          "detailPageURL" => "https://amazon.com/dp/1400079985",
          "itemInfo" => {
            "title" => {"displayValue" => "War and Peace (Vintage Classics)"},
            "byLineInfo" => {"manufacturer" => {"displayValue" => "Vintage"}},
            "classifications" => {"binding" => {"displayValue" => "Paperback"}},
            "contentInfo" => {
              "pagesCount" => {"displayValue" => 1296},
              "publicationDate" => {"displayValue" => "2008-10-14T00:00:01Z"}
            }
          },
          "images" => {"primary" => {"large" => {"url" => "https://images.amazon.com/wp.jpg"}}},
          "browseNodeInfo" => {"websiteSalesRank" => {"salesRank" => 4211}},
          "offersV2" => {"listings" => [
            {"condition" => {"value" => "New"}, "price" => {"money" => {"amount" => 14.99}}}
          ]}
        }
      end

      def ebook_product(asin, image_url, rank)
        amazon_product.deep_merge(
          "asin" => asin,
          "detailPageURL" => "https://amazon.com/dp/#{asin}",
          "itemInfo" => {"classifications" => {"binding" => {"displayValue" => "Kindle Edition"}}},
          "browseNodeInfo" => {"websiteSalesRank" => {"salesRank" => rank}},
          "images" => {"primary" => {"large" => {"url" => image_url}}}
        )
      end

      def stub_ai_match
        ai_result = stub(
          success?: true,
          data: {matching_results: [
            {asin: "1400079985", title: "War and Peace", author: "Leo Tolstoy", explanation: "Same work"}
          ]}
        )
        ::Services::Ai::Tasks::Books::AmazonBookMatchTask.any_instance.stubs(:call).returns(ai_result)
      end

      def stub_ai_match_for(asins)
        matching_results = asins.map do |asin|
          {asin: asin, title: "War and Peace", author: "Leo Tolstoy", explanation: "Same work"}
        end
        ai_result = stub(success?: true, data: {matching_results: matching_results})
        ::Services::Ai::Tasks::Books::AmazonBookMatchTask.any_instance.stubs(:call).returns(ai_result)
      end

      def sync_ok
        ::Services::Books::BuyLinks::Sync::Result.new(success?: true, data: {amazon: nil, bookshop: nil}, errors: [])
      end

      def jpeg(width = 500, height = 750)
        Vips::Image.black(width, height).write_to_buffer(".jpg")
      end

      # SafeDownload resolves the host itself (WebMock does not intercept DNS),
      # so the host is pinned to a public documentation address: no live lookup.
      def stub_image(url = "https://images.amazon.com/wp.jpg", body: jpeg)
        uri = URI.parse(url)
        Addrinfo.stubs(:getaddrinfo).with(uri.host, uri.port, nil, :STREAM).returns([Addrinfo.tcp("93.184.216.34", uri.port)])
        stub_request(:get, url).to_return(status: 200, body: body, headers: {"Content-Type" => "image/jpeg"})
      end
    end
  end
end
