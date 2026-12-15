require "test_helper"

module Books
  class CountrySlugResolverTest < ActiveSupport::TestCase
    def stub_map(merge: {})
      Services::Books::Countries::CleanupMap.stubs(:load).returns(
        Services::Books::Countries::CleanupMap.new(merges: merge, deletions: {})
      )
    end

    test "a live slug resolves to its country" do
      stub_map

      assert_equal books_countries(:french), Books::CountrySlugResolver.call("french")
    end

    test "a merged slug resolves to the survivor" do
      stub_map(merge: {"francais" => "french"})

      assert_equal books_countries(:french), Books::CountrySlugResolver.call("francais")
    end

    test "a merged slug whose survivor row is missing resolves to nil" do
      stub_map(merge: {"francais" => "atlantean"})

      assert_nil Books::CountrySlugResolver.call("francais")
    end

    test "an unknown slug resolves to nil" do
      stub_map

      assert_nil Books::CountrySlugResolver.call("krakatoa")
    end
  end
end
