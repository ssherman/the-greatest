# frozen_string_literal: true

require "test_helper"

class AuthorDuplicatesInitializerTest < ActiveSupport::TestCase
  KEY = "BOOKS_IMPORT_AUTHOR_LIST_CHECK"

  # Reloads the initializer under the given ENV, then puts the app's config and ENV back.
  def reload_with(value)
    config = Rails.application.config.x
    saved_env = ENV[KEY]
    saved = config.author_duplicates.import_check_enabled
    value.nil? ? ENV.delete(KEY) : ENV[KEY] = value
    load Rails.root.join("config/initializers/author_duplicates.rb")
    yield config.author_duplicates.import_check_enabled
  ensure
    saved_env.nil? ? ENV.delete(KEY) : ENV[KEY] = saved_env
    config.author_duplicates.import_check_enabled = saved
  end

  test "the import check is on when the variable is unset or anything but 0 or false" do
    [nil, "1", "true", "", "yes"].each do |raw|
      reload_with(raw) { |enabled| assert_equal true, enabled, "for #{raw.inspect}" }
    end
  end

  test "0 and false, in any case, turn it off" do
    %w[0 false FALSE False].each do |raw|
      reload_with(raw) { |enabled| assert_equal false, enabled, "for #{raw.inspect}" }
    end
  end
end
