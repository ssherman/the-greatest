# frozen_string_literal: true

require "test_helper"

class BooksAdsInitializerTest < ActiveSupport::TestCase
  ENV_KEYS = %w[BOOKS_ADS_ENABLED BOOKS_ADS_GRID_SLOT BOOKS_ADS_REAL_LOAD_AFTER_SECONDS].freeze

  # Reloads the initializer under the given ENV, then puts the app's config and ENV back.
  def reload_with(env)
    config = Rails.application.config.x
    saved = config.books_ads
    saved_env = ENV.to_h.slice(*ENV_KEYS)
    ENV_KEYS.each { |key| ENV.delete(key) }
    env.each { |key, value| ENV[key] = value }
    load Rails.root.join("config/initializers/books_ads.rb")
    yield config.books_ads
  ensure
    ENV_KEYS.each { |key| ENV.delete(key) }
    saved_env.each { |key, value| ENV[key] = value }
    config.books_ads = saved
  end

  test "the real-load interval defaults to 180 seconds" do
    reload_with({}) { |ads| assert_equal 180, ads.real_load_after_seconds }
  end

  test "a whole number of seconds is used as given, including 0" do
    {"240" => 240, "0" => 0}.each do |raw, seconds|
      reload_with("BOOKS_ADS_REAL_LOAD_AFTER_SECONDS" => raw) { |ads| assert_equal seconds, ads.real_load_after_seconds }
    end
  end

  # .to_i turned a typo into 0, the most aggressive setting (every click a real
  # load). Raising instead would crash boot, which takes down music and games.
  test "a value that is not a whole number of seconds, or is negative, falls back to 180" do
    ["3 minutes", "abc", "", "-5", "1.5"].each do |raw|
      reload_with("BOOKS_ADS_REAL_LOAD_AFTER_SECONDS" => raw) do |ads|
        assert_equal 180, ads.real_load_after_seconds, "for #{raw.inspect}"
      end
    end
  end
end
