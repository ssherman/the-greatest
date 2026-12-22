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

  test "the import check is off when the variable is unset or anything but 1 or true" do
    [nil, "", "0", "false", "yes", "on"].each do |raw|
      reload_with(raw) { |enabled| assert_equal false, enabled, "for #{raw.inspect}" }
    end
  end

  test "1 and true, in any case, turn it on" do
    %w[1 true TRUE True].each do |raw|
      reload_with(raw) { |enabled| assert_equal true, enabled, "for #{raw.inspect}" }
    end
  end
end
