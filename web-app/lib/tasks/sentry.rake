# frozen_string_literal: true

namespace :sentry do
  desc "Send one test error to Sentry to verify that errors are reported and emailed"
  task smoke: :environment do
    # No background thread, so the send has finished before the task ends. No client
    # reports, because a refused send would be retried, and raise, as the task exits.
    started = ErrorTracking.start(web_server: true) do |config|
      config.background_worker_threads = 0
      config.send_client_reports = false
    end
    abort "SENTRY_DSN is not set, or is not a usable DSN" unless started

    event = begin
      raise ErrorTracking::SmokeTest, "Test error sent by sentry:smoke at #{Time.current.iso8601}"
    rescue ErrorTracking::SmokeTest => error
      # A fingerprint of its own makes each run a new issue, which is what sends an email.
      Sentry.capture_exception(error, fingerprint: ["sentry-smoke", SecureRandom.uuid])
    end

    abort "Sentry did not accept the test error; the reason is in the Rails log" if event.nil?
    if Sentry.get_current_client.transport.any_rate_limited?
      abort "Sentry refused the test error: the account is over its quota or rate limited"
    end

    puts "Sent test error #{event.event_id}. This is finished only when the alert email arrives."
  end
end
