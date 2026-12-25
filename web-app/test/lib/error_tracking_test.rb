# frozen_string_literal: true

require "test_helper"

class ErrorTrackingTest < ActiveSupport::TestCase
  teardown { Sentry.close if Sentry.initialized? }

  test "does not start without a DSN, or with a blank one" do
    refute ErrorTracking.start(dsn: nil, web_server: true)
    refute ErrorTracking.start(dsn: "  ", web_server: true)
    refute Sentry.initialized?
  end

  ["not a dsn", "foo", "https://example.org/1"].each do |bad|
    test "the malformed DSN #{bad.inspect} logs a warning without the value and does not raise" do
      Rails.logger.expects(:warn).with { |line| line.include?("SENTRY_DSN") && line.exclude?(bad) }

      refute ErrorTracking.start(dsn: bad, web_server: true)
      refute Sentry.initialized?
    end
  end

  test "does not start outside the web server" do
    refute ErrorTracking.start(dsn: ErrorTrackingHelper::DSN, web_server: false)
    refute Sentry.initialized?
  end

  test "a failure while starting does not stop the app from booting" do
    Sentry.stubs(:init).raises(ArgumentError, "bad setting")

    refute ErrorTracking.start(dsn: ErrorTrackingHelper::DSN, web_server: true)
  end

  test "report does nothing when not started" do
    assert_nil ErrorTracking.report(RuntimeError.new("boom"))
  end

  test "report never raises when Sentry fails" do
    with_error_tracking do
      Sentry.stubs(:capture_exception).raises("sentry is broken")

      assert_nil ErrorTracking.report(RuntimeError.new("boom"))
    end
  end

  test "report sends the exception" do
    with_error_tracking do
      assert_nil ErrorTracking.report(raised(RuntimeError, "boom"))

      assert_equal ["RuntimeError"], sentry_reports.map { |report| report.dig("exception", "values", 0, "type") }
    end
  end

  test "the 31st copy of an error is not sent, and a different error still is" do
    with_error_tracking do
      31.times { ErrorTracking.report(raised(RuntimeError, "boom")) }
      ErrorTracking.report(raised(ArgumentError, "other"))

      types = sentry_reports.map { |report| report.dig("exception", "values", 0, "type") }
      assert_equal({"RuntimeError" => 30, "ArgumentError" => 1}, types.tally)
    end
  end

  test "the same error raised from two places counts as two errors" do
    with_error_tracking do
      31.times { ErrorTracking.report(raised(RuntimeError, "boom")) }
      ErrorTracking.report(raised_elsewhere(RuntimeError, "boom"))

      assert_equal 31, sentry_reports.size
    end
  end

  test "email addresses and database detail lines are gone from every exception in the chain" do
    message = "PG::UniqueViolation: ERROR:  duplicate key a@b.org\nDETAIL:  Key (name)=(Jane Doe) already exists."

    with_error_tracking do
      ErrorTracking.report(raised_from(ActiveRecord::RecordNotUnique.new(message), RuntimeError.new(message)))

      values = sentry_reports.sole.dig("exception", "values").map { |value| value["value"] }
      assert_equal 2, values.size
      values.each { |value| assert_equal "PG::UniqueViolation: ERROR:  duplicate key [email]", value.delete_suffix(" (ActiveRecord::RecordNotUnique)").delete_suffix(" (RuntimeError)") }
    end
  end

  # The session flusher sends from its own thread once a minute, so no request
  # test would notice it.
  test "nothing is recorded about requests that succeed" do
    with_error_tracking do
      refute Sentry.configuration.session_tracking?
      refute Sentry.configuration.tracing_enabled?
    end
  end

  # Asserted on the settings: WebMock replaces the Net::HTTP class Sentry
  # patches, so a stubbed request never carries the headers either way.
  test "calls to other services are left alone" do
    with_error_tracking do
      refute Sentry.configuration.propagate_traces
      assert_empty Sentry.configuration.trace_propagation_targets
      assert_equal [:puma], Sentry.configuration.enabled_patches
    end
  end

  test "an error with no message is still reported" do
    with_error_tracking do
      ErrorTracking.report(raised(RuntimeError, "bad \xFF byte"))
      ErrorTracking.report(raised(StandardError, ""))

      assert_equal 2, sentry_reports.size
    end
  end

  private

  # All of these raise from fixed lines: the flood cap tells errors apart by where they come from.
  def raised(type, message)
    raise type, message
  rescue => error
    error
  end

  def raised_elsewhere(type, message)
    raise type, message
  rescue => error
    error
  end

  def raised_from(cause, error)
    raise cause
  rescue
    begin
      raise error
    rescue => wrapped
      wrapped
    end
  end
end
