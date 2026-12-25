# frozen_string_literal: true

require "test_helper"
require "rake"

class SentryRakeTest < ActiveSupport::TestCase
  setup do
    unless Rake::Task.task_defined?("sentry:smoke")
      Rake::Task.define_task(:environment) {} unless Rake::Task.task_defined?(:environment)
      silence_warnings { load Rails.root.join("lib/tasks/sentry.rake").to_s }
    end
    Rake::Task["sentry:smoke"].reenable
  end

  teardown { Sentry.close if Sentry.initialized? }

  [nil, "foo"].each do |dsn|
    test "aborts when SENTRY_DSN is #{dsn.inspect}" do
      with_env("SENTRY_DSN" => dsn) do
        _out, err = capture_io { assert_raises(SystemExit) { Rake::Task["sentry:smoke"].invoke } }
        assert_match(/SENTRY_DSN/, err)
      end
    end
  end

  test "sends one test error and prints its id" do
    sent = []
    Sentry::HTTPTransport.any_instance.stubs(:send_data).with { |data| sent << data }

    with_env("SENTRY_DSN" => ErrorTrackingHelper::DSN) do
      out, _err = capture_io { Rake::Task["sentry:smoke"].invoke }

      assert_equal 1, sent.size
      assert_includes sent.sole, "ErrorTracking::SmokeTest"
      event_id = JSON.parse(sent.sole.lines.first).fetch("event_id")
      assert_includes out, event_id
    end
  end

  test "aborts when Sentry refuses the error" do
    Sentry::HTTPTransport.any_instance.stubs(:send_data).raises(Sentry::ExternalError, "the server responded with status 401")

    with_env("SENTRY_DSN" => ErrorTrackingHelper::DSN) do
      _out, err = capture_io { assert_raises(SystemExit) { Rake::Task["sentry:smoke"].invoke } }
      assert_match(/did not accept/, err)
    end
  end

  # Sentry answers an account that is over its quota with a rate limit, which the
  # SDK only logs at debug level.
  test "aborts when the account is over its quota" do
    stub_request(:post, %r{\Ahttp://sentry\.localdomain/})
      .to_return(status: 429, headers: {"X-Sentry-Rate-Limits" => "3600:error:organization:error_usage_exceeded"})

    with_env("SENTRY_DSN" => ErrorTrackingHelper::DSN) do
      _out, err = capture_io { assert_raises(SystemExit) { Rake::Task["sentry:smoke"].invoke } }
      assert_match(/quota/, err)
    end
  end

  # Sentry emails about new issues, so a second run must not join the first one's.
  test "every run is a new issue" do
    sent = []
    Sentry::HTTPTransport.any_instance.stubs(:send_data).with { |data| sent << data }

    with_env("SENTRY_DSN" => ErrorTrackingHelper::DSN) do
      capture_io do
        2.times do
          Rake::Task["sentry:smoke"].reenable
          Rake::Task["sentry:smoke"].invoke
        end
      end
    end

    fingerprints = sent.map { |data| JSON.parse(data.lines.last).fetch("fingerprint") }
    assert_equal 2, fingerprints.uniq.size
  end
end
