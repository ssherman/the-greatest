# frozen_string_literal: true

require "test_helper"

class RankingConfigurations::RefreshCapTest < ActiveSupport::TestCase
  setup do
    @user = users(:regular_user)
    @store = ActiveSupport::Cache::MemoryStore.new
    @key = RankingConfigurations::RefreshCap.cache_key(@user)
  end

  test "cache_key is exactly the key Rails' rate_limit writes" do
    assert_equal "rate-limit:ranking-configurations:refresh:#{@user.id}", @key
  end

  test "remaining is the full limit on an empty store" do
    assert_equal 20, RankingConfigurations::RefreshCap.remaining(@user, store: @store)
  end

  test "remaining counts down with each increment" do
    3.times { @store.increment(@key, 1, expires_in: RankingConfigurations::RefreshCap::WINDOW) }

    assert_equal 17, RankingConfigurations::RefreshCap.remaining(@user, store: @store)
  end

  test "remaining never goes below zero" do
    25.times { @store.increment(@key, 1, expires_in: RankingConfigurations::RefreshCap::WINDOW) }

    assert_equal 0, RankingConfigurations::RefreshCap.remaining(@user, store: @store)
  end
end
