# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module BuyLinks
      class BookshopCheckTest < ActiveSupport::TestCase
        PAGE = Struct.new(:status, :final_url)

        setup do
          @book = books_books(:crime_and_punishment)
          @seq = 0
          @client = mock
        end

        def make_edition(isbn13: nil, asin: nil, rank: 100, binding: :hardcover, language: :english)
          @seq += 1
          edition = @book.editions.create!(
            title: "Edition #{@seq}", book_binding: binding, popularity: rank,
            language: languages(language), metadata: {}
          )
          edition.identifiers.create!(identifier_type: :books_edition_isbn13, value: isbn13) if isbn13
          edition.identifiers.create!(identifier_type: :books_edition_asin, value: asin) if asin
          edition
        end

        def amazon_row(edition)
          @book.buy_links.create!(store: :amazon, code: "B00AMZ", variantable: edition, status: :available, checked_at: Time.current)
        end

        def bookshop_row(**attrs)
          @book.buy_links.create!({store: :bookshop_org}.merge(attrs))
        end

        def url(isbn) = "https://bookshop.org/a/105133/#{isbn}"

        def product(isbn) = PAGE.new(200, "https://bookshop.org/p/books/x/abc?ean=#{isbn}&affiliate=105133")

        def not_found = PAGE.new(404, "https://bookshop.org/a/105133/x")

        def stub_fetch(isbn, page)
          @client.expects(:fetch).with(url(isbn), anything).returns(page)
        end

        def check = BookshopCheck.call(book: @book, client: @client)

        def row = @book.buy_links.reload.find_by(store: :bookshop_org)

        test "the buy edition's ISBN is tried first and wins when stocked" do
          edition = make_edition(isbn13: "9780385474542", rank: 5)
          other = make_edition(isbn13: "9780140449136", rank: 1)
          amazon_row(edition)
          stub_fetch("9780385474542", product("9780385474542"))
          @client.expects(:fetch).with(url(other.identifiers.first.value), anything).never

          result = check

          assert result.success?
          assert_equal :available, result.data[:outcome]
          assert_equal [edition, "9780385474542", "available"], [row.variantable, row.code, row.status]
          assert_not_nil row.checked_at
        end

        test "404 on the buy edition falls through to the legacy code" do
          edition = make_edition(isbn13: "9780385474542")
          amazon_row(edition)
          bookshop_row(legacy_code: "9780140449136")
          stub_fetch("9780385474542", not_found)
          stub_fetch("9780140449136", product("9780140449136"))

          result = check

          assert_equal :available, result.data[:outcome]
          assert_equal "9780140449136", row.code
          assert_nil row.variantable
          assert row.available?
        end

        test "falls through to other editions by sales rank" do
          buy = make_edition(isbn13: "9780385474542", rank: 50)
          make_edition(isbn13: "9780140449136", rank: 90)
          make_edition(isbn13: "9780679734505", rank: 10)
          unranked = make_edition(isbn13: "9780141439570", rank: nil)
          amazon_row(buy)
          sequence = sequence("fetches")
          [["9780385474542", not_found], ["9780679734505", not_found], ["9780140449136", not_found]].each do |isbn, page|
            @client.expects(:fetch).with(url(isbn), anything).returns(page).in_sequence(sequence)
          end
          @client.expects(:fetch).with(url("9780141439570"), anything).returns(product("9780141439570")).in_sequence(sequence)

          check

          assert_equal [unranked, "9780141439570"], [row.variantable, row.code]
        end

        test "an English edition with a worse rank is tried before a better-ranked French one" do
          buy = make_edition(isbn13: "9780385474542", rank: 50)
          make_edition(isbn13: "9780140449136", rank: 1, language: :french)
          make_edition(isbn13: "9780679734505", rank: 90)
          amazon_row(buy)
          sequence = sequence("fetches")
          @client.expects(:fetch).with(url("9780385474542"), anything).returns(not_found).in_sequence(sequence)
          @client.expects(:fetch).with(url("9780679734505"), anything).returns(product("9780679734505")).in_sequence(sequence)
          @client.expects(:fetch).with(url("9780140449136"), anything).never

          check

          assert_equal "9780679734505", row.code
        end

        test "a B0 ASIN with no ISBN-13 skips straight to the next candidate" do
          buy = make_edition(asin: "B00ABCDEFG", rank: 1)
          next_edition = make_edition(isbn13: "9780140449136", rank: 2)
          amazon_row(buy)
          stub_fetch("9780140449136", product("9780140449136"))

          check

          assert_equal [next_edition, "9780140449136"], [row.variantable, row.code]
        end

        test "an ISBN-10 ASIN counts as its ISBN-13" do
          buy = make_edition(asin: "0385474547")
          amazon_row(buy)
          stub_fetch("9780385474542", product("9780385474542"))

          check

          assert_equal "9780385474542", row.code
        end

        test "nothing stocked marks the row unavailable and keeps legacy_code" do
          edition = make_edition(isbn13: "9780385474542")
          amazon_row(edition)
          bookshop_row(legacy_code: "9780140449136", code: "9780140449136", status: :available, variantable: edition)
          stub_fetch("9780385474542", not_found)
          stub_fetch("9780140449136", not_found)

          result = check

          assert_equal :unavailable, result.data[:outcome]
          assert row.unavailable?
          assert_nil row.code
          assert_nil row.variantable
          assert_equal "9780140449136", row.legacy_code
          assert_not_nil row.checked_at
        end

        test "a candidate shared by several sources is fetched once" do
          edition = make_edition(isbn13: "9780385474542")
          amazon_row(edition)
          bookshop_row(legacy_code: "9780385474542")
          @client.expects(:fetch).with(url("9780385474542"), anything).once.returns(not_found)

          check
        end

        test "inconclusive answers raise and write nothing" do
          edition = make_edition(isbn13: "9780385474542")
          amazon_row(edition)
          bookshop_row(status: :unchecked)
          [PAGE.new(403, "https://bookshop.org/x"), PAGE.new(500, "https://bookshop.org/x"),
            PAGE.new(200, "https://bookshop.org/")].each do |page|
            client = mock
            client.expects(:fetch).returns(page)

            assert_raises(BookshopCheck::Inconclusive) { BookshopCheck.call(book: @book, client: client) }
            assert row.unchecked?
            assert_nil row.checked_at
          end
        end

        test "a fetcher timeout propagates and writes nothing" do
          edition = make_edition(isbn13: "9780385474542")
          amazon_row(edition)
          bookshop_row
          @client.expects(:fetch).raises(::PageFetcher::Exceptions::TimeoutError.new("slow"))

          assert_raises(::PageFetcher::Exceptions::TimeoutError) { check }
          assert_nil row.checked_at
        end

        test "pinned or hidden rows are skipped without fetching" do
          make_edition(isbn13: "9780385474542")
          @client.expects(:fetch).never

          bookshop_row(pinned_code: "9780140449136")
          assert_equal :skipped, check.data[:outcome]

          row.update!(pinned_code: nil, hidden: true)
          assert_equal :skipped, check.data[:outcome]
          assert_nil row.checked_at
        end

        test "a rejected ISBN is never a candidate, legacy_code included" do
          rejected = make_edition(isbn13: "9780140449136", rank: 1)
          make_edition(isbn13: "9780385474542", rank: 2)
          ::Books::IdentifierRejection.create!(
            book: @book, family: :isbn, value: "9780140449136", note: "wrong book", rejected_by: users(:admin_user), removed_rows: []
          )
          bookshop_row(legacy_code: "9780140449136")
          # An edition's ISBN stored before the rejection existed would still sit on it.
          assert_equal "9780140449136", rejected.identifiers.first.value
          @client.expects(:fetch).with(url("9780140449136"), anything).never
          stub_fetch("9780385474542", product("9780385474542"))

          assert_equal "9780385474542", check.data[:link].code
        end

        test "non-physical editions are not candidates" do
          make_edition(isbn13: "9780385474542", binding: :ebook)
          @client.expects(:fetch).never

          assert_equal :unavailable, check.data[:outcome]
        end
      end
    end
  end
end
