require "test_helper"

module Books
  class AmazonRefreshPauseTest < ActiveSupport::TestCase
    setup do
      @original = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
    end

    teardown { Rails.cache = @original }

    test "not paused by default" do
      assert_nil AmazonRefreshPause.remaining
    end

    test "start! pauses for about ten minutes" do
      AmazonRefreshPause.start!

      assert_in_delta 600, AmazonRefreshPause.remaining, 5
    end
  end
end
