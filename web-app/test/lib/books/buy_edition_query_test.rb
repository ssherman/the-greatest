require "test_helper"

module Books
  class BuyEditionQueryTest < ActiveSupport::TestCase
    setup do
      @book = books_books(:crime_and_punishment)
      @seq = 0
    end

    def make_edition(binding: :hardcover, rank: nil, new_listing: true, language: languages(:english), asin: true)
      @seq += 1
      listings = [{"condition" => {"value" => new_listing ? "New" : "Used"}}]
      edition = @book.editions.create!(
        title: "Edition #{@seq}", book_binding: binding, popularity: rank, language: language,
        metadata: {"amazon" => {"offersV2" => {"listings" => listings}}}
      )
      edition.identifiers.create!(identifier_type: :books_edition_asin, value: "B00TEST#{@seq}") if asin
      edition
    end

    def pick(fresh: [])
      Books::BuyEditionQuery.new(book: @book, fresh_edition_ids: fresh).call
    end

    test "lowest sales rank wins among New-listing physical editions" do
      make_edition(rank: 9_000)
      best = make_edition(rank: 500)
      assert_equal best, pick
    end

    test "a New listing beats a better rank that is used-only" do
      new_one = make_edition(rank: 9_000)
      make_edition(rank: 500, new_listing: false)
      assert_equal new_one, pick
    end

    test "falls back to used-only when no edition has a New listing" do
      make_edition(rank: 9_000, new_listing: false)
      best = make_edition(rank: 500, new_listing: false)
      assert_equal best, pick
    end

    test "never picks ebook or audiobook" do
      make_edition(binding: :ebook, rank: 1)
      make_edition(binding: :audiobook, rank: 2)
      assert_nil pick
    end

    test "skips an edition without an ASIN" do
      make_edition(rank: 1, asin: false)
      with_asin = make_edition(rank: 900)
      assert_equal with_asin, pick
    end

    test "an English or unknown-language edition beats a better-ranked translation" do
      make_edition(rank: 10, language: languages(:french))
      english = make_edition(rank: 900)
      assert_equal english, pick

      english.destroy!
      unknown = make_edition(rank: 900, language: nil)
      assert_equal unknown, pick
    end

    test "a book with only translations still gets one" do
      french = make_edition(rank: 10, language: languages(:french))
      assert_equal french, pick
    end

    test "fresh editions beat stale ones" do
      make_edition(rank: 1)
      fresh = make_edition(rank: 5_000)
      assert_equal fresh, pick(fresh: [fresh.id])
    end

    test "nil popularity sorts last" do
      make_edition(rank: nil)
      ranked = make_edition(rank: 70_000)
      assert_equal ranked, pick
    end

    test "preloads identifiers and language rather than querying per edition" do
      4.times { |i| make_edition(rank: i + 1) }
      queries = capture_sql { pick }
      assert_operator queries.size, :<=, 3, queries.join("\n")
    end

    test "asin_for prefers the metadata ASIN, else the lowest-id identifier" do
      edition = make_edition(rank: 1, asin: false)
      edition.identifiers.create!(identifier_type: :books_edition_asin, value: "B0OLDASIN")
      edition.identifiers.create!(identifier_type: :books_edition_asin, value: "B0NEWASIN")

      edition.update!(metadata: edition.metadata.deep_merge("amazon" => {"asin" => "B0NEWASIN"}))
      assert_equal "B0NEWASIN", Books::BuyEditionQuery.asin_for(Books::Edition.find(edition.id))

      edition.update!(metadata: edition.metadata.deep_merge("amazon" => {"asin" => nil}))
      assert_equal "B0OLDASIN", Books::BuyEditionQuery.asin_for(Books::Edition.find(edition.id))
    end

    test "new_listing? and asin_for read the edition" do
      edition = make_edition(rank: 1)
      used = make_edition(rank: 2, new_listing: false)
      assert Books::BuyEditionQuery.new_listing?(edition)
      assert_not Books::BuyEditionQuery.new_listing?(used)
      assert_not Books::BuyEditionQuery.new_listing?(@book.editions.create!(title: "bare"))
      assert_equal "B00TEST1", Books::BuyEditionQuery.asin_for(edition)
      assert_nil Books::BuyEditionQuery.asin_for(@book.editions.create!(title: "none"))
    end
  end
end
