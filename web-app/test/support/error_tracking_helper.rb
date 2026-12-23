# frozen_string_literal: true

require "sentry/test_helper"

# Starts Sentry for the length of a block with a transport that keeps reports in
# memory. Outside the block Sentry is not started, as in the rest of the suite.
module ErrorTrackingHelper
  DSN = Sentry::TestHelper::DUMMY_DSN

  def with_error_tracking
    started = ErrorTracking.start(dsn: DSN, web_server: true) do |config|
      config.transport.transport_class = Sentry::DummyTransport
      config.background_worker_threads = 0
    end
    assert started, "expected error tracking to start"
    yield
  ensure
    Sentry.close if Sentry.initialized?
  end

  # What would have been sent, as Sentry would receive it.
  def sentry_reports = sentry_transport.events.map(&:to_json_compatible)

  # The main hub's transport: each request works on a clone of that hub.
  def sentry_transport = Sentry.get_main_hub.current_client.transport
end
