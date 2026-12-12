require "test_helper"

module BuyLinks
  class StoresTest < ActiveSupport::TestCase
    test "for resolves symbols and strings to store classes" do
      assert_equal BuyLinks::Stores::Amazon, BuyLinks::Stores.for(:amazon)
      assert_equal BuyLinks::Stores::BookshopOrg, BuyLinks::Stores.for("bookshop_org")
    end

    test "for raises KeyError on an unknown store" do
      assert_raises(KeyError) { BuyLinks::Stores.for(:kobo) }
    end

    test "display names" do
      assert_equal "Amazon", BuyLinks::Stores::Amazon.display_name
      assert_equal "Bookshop.org", BuyLinks::Stores::BookshopOrg.display_name
    end

    test "amazon normalize_code accepts a bare ASIN and upcases it" do
      assert_equal "B0ABCDEFGH", BuyLinks::Stores::Amazon.normalize_code(" b0abcdefgh ")
      assert_equal "0140447938", BuyLinks::Stores::Amazon.normalize_code("0140447938")
    end

    test "amazon normalize_code rejects anything else" do
      ["", nil, "short", "B0ABCDEFGHI", "B0XXXX?tag=other#", "https://amazon.com/dp/B0ABCDEFGH", "B0ABC-EFGH"].each do |raw|
        assert_nil BuyLinks::Stores::Amazon.normalize_code(raw), raw.inspect
      end
    end

    test "bookshop normalize_code returns a bare ISBN-13" do
      assert_equal "9780140447934", BuyLinks::Stores::BookshopOrg.normalize_code("978-0-14-044793-4")
      assert_equal "9780140447934", BuyLinks::Stores::BookshopOrg.normalize_code("0140447938")
    end

    test "bookshop normalize_code rejects invalid input" do
      ["", nil, "12345", "9780140447935", "9780140447934?x=1#"].each do |raw|
        assert_nil BuyLinks::Stores::BookshopOrg.normalize_code(raw), raw.inspect
      end
    end
  end
end
