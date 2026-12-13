# frozen_string_literal: true

require "test_helper"

class Books::Goodreads::RecoverImportsJobTest < ActiveSupport::TestCase
  test "runs the recovery sweep" do
    ::Services::Books::GoodreadsImports::RecoverImports.expects(:call)

    Books::Goodreads::RecoverImportsJob.new.perform
  end

  test "runs on the default queue without retries" do
    options = Books::Goodreads::RecoverImportsJob.get_sidekiq_options
    assert_equal ["default", 0], [options["queue"].to_s, options["retry"]]
  end

  test "is scheduled every 10 minutes" do
    schedule = YAML.load_file(Rails.root.join("config/schedule.yml"))
    assert schedule.values.any? { |job| job["class"] == "Books::Goodreads::RecoverImportsJob" && job["cron"] == "*/10 * * * *" }
  end
end
