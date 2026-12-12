require "test_helper"

module BuyLinks
  class ConfigTest < ActiveSupport::TestCase
    test "parse_cutoff parses an ISO 8601 time" do
      assert_equal Time.utc(2026, 10, 1), BuyLinks::Config.parse_cutoff("2026-10-01T00:00:00Z")
    end

    test "parse_cutoff returns nil for blank" do
      assert_nil BuyLinks::Config.parse_cutoff("")
      assert_nil BuyLinks::Config.parse_cutoff(nil)
    end

    test "parse_cutoff returns nil and logs for garbage" do
      Rails.logger.expects(:error).with(regexp_matches(/BOOKS_AMAZON_FIRST_PASS_CUTOFF/))

      assert_nil BuyLinks::Config.parse_cutoff("next tuesday")
    end
  end
end
