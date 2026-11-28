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
  end
end
