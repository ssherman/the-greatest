require "test_helper"

module Books
  class LegacyViewPathTest < ActiveSupport::TestCase
    def target(path, query_string = "")
      Books::LegacyViewPath.target(path: path, query_string: query_string)
    end

    test "strips the prefix from a filter path" do
      assert_equal "/the-greatest/repatriation,memoir/books",
        target("/v/table/the-greatest/repatriation,memoir/books")
    end

    test "keeps the rest of a long filter path" do
      rest = "/the-greatest/horror/books/written-by/persian,belgian,scottish/authors/from/-10000/to/1935"
      assert_equal rest, target("/v/table#{rest}")
    end

    test "strips grid too" do
      rest = "/the-greatest/fiction/books/written-by/scottish,argentinian/authors/since/1973"
      assert_equal rest, target("/v/grid#{rest}")
    end

    test "keeps the query string" do
      assert_equal "/the-greatest/fiction/books?ref=x&a=1",
        target("/v/grid/the-greatest/fiction/books", "ref=x&a=1")
    end

    test "keeps the rc segment" do
      assert_equal "/rc/47/the-greatest/horror/books", target("/v/table/rc/47/the-greatest/horror/books")
    end

    test "the-greatest-books goes to root" do
      assert_equal "/", target("/v/table/the-greatest-books")
    end

    test "page 1 goes to root" do
      assert_equal "/", target("/v/grid/page/1")
    end

    test "other pages keep their number" do
      assert_equal "/page/3", target("/v/grid/page/3")
    end

    test "collection duplicate goes to the bare slug" do
      assert_equal "/women", target("/v/table/women/the-greatest-books")
    end

    test "collection the-greatest/books goes to the bare slug" do
      assert_equal "/africa", target("/v/table/africa/the-greatest/books")
    end

    test "collection duplicate keeps its page" do
      assert_equal "/africa/page/3", target("/v/table/africa/the-greatest/books/page/3")
    end

    test "collection filter is kept" do
      assert_equal "/women/the-greatest/satire/books", target("/v/table/women/the-greatest/satire/books")
    end

    test "a bare collection" do
      assert_equal "/africa", target("/v/grid/africa")
    end

    test "keeps encoded bytes" do
      rest = "/the-greatest-books/written-by/french%252Cbulgarian/authors"
      assert_equal rest, target("/v/table#{rest}")
    end

    test "encodes characters URI rejects" do
      assert_equal "/the-greatest/a%7Cb/books", target("/v/table/the-greatest/a|b/books")
    end

    test "a trailing slash" do
      assert_equal "/", target("/v/table/")
    end

    test "a query string with characters URI rejects still parses" do
      result = target("/v/table/the-greatest/fiction/books", "q=a|b")

      assert_nothing_raised { URI.parse(result) }
    end
  end
end
