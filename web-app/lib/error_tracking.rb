# frozen_string_literal: true

require_relative "error_tracking/scrubber"
require_relative "error_tracking/flood_cap"

# The app's only contact with Sentry: emails the owner when a page or API
# request hits an exception nobody handled. docs/features/error-tracking.md.
#
# sentry-rails' middleware reports what escapes a request. Code that catches an
# exception and shows the visitor a failure instead calls `report`.
#
# Required by config/initializers/sentry.rb and ignored by the autoloader.
module ErrorTracking
  # The only request headers a report may carry. Cookies, the referrer (it can
  # hold a search) and every IP header stay out because they are not listed.
  REQUEST_HEADERS = %w[user-agent content-type accept x-request-id].freeze

  # What `bin/rails sentry:smoke` sends.
  class SmokeTest < StandardError; end

  class << self
    # Returns whether Sentry started. It must never stop the app from booting:
    # bin/docker-entrypoint would crash-loop and take every site down.
    # The block runs last, so a caller can override a setting.
    def start(dsn: ENV["SENTRY_DSN"], web_server: web_server?)
      return false if dsn.blank? || !web_server
      return warn_bad_dsn unless valid_dsn?(dsn)

      Sentry.init do |config|
        config.dsn = dsn
        apply_settings(config)
        yield config if block_given?
      end
      Rails.logger.info("Error tracking started")
      true
    rescue => error
      Rails.logger.error("Error tracking did not start: #{error.class}")
      false
    end

    # Only `bin/rails server`, which is what the web container runs. Without this
    # check sentry-rails would also report failed mail jobs from the Sidekiq
    # worker and crashed `rails runner` commands.
    def web_server?
      defined?(::Rails::Server).present?
    end

    def report(error)
      Sentry.capture_exception(error)
      nil
    rescue => failure
      Rails.logger.error("Error report failed: #{failure.class}")
      nil
    end

    # For a user the request has already loaded; this never looks one up.
    def identify(user_id)
      Sentry.set_user(id: user_id)
      nil
    end

    def tag_site(domain)
      Sentry.set_tags(site: domain)
      nil
    end

    private

    def valid_dsn?(dsn)
      Sentry::DSN.new(dsn).valid?
    rescue
      false
    end

    # Never the value: this log is not a place for a key.
    def warn_bad_dsn
      Rails.logger.warn("SENTRY_DSN is not a usable DSN; errors are not being reported")
      false
    end

    def apply_settings(config)
      config.project_root = Rails.root.to_s

      # Exceptions only: a request that succeeds sends nothing.
      config.traces_sample_rate = nil
      config.traces_sampler = nil
      config.auto_session_tracking = false
      config.breadcrumbs_logger = []
      config.rails.register_error_subscriber = false
      config.rails.structured_logging.enabled = false

      # No Sentry headers on calls to Amazon, OpenAI, Stripe and the rest, and
      # nothing of Sentry's inside queued mail jobs.
      config.propagate_traces = false
      config.trace_propagation_targets = []
      config.enabled_patches = [:puma]
      config.rails.skippable_job_adapters = ["ActiveJob::QueueAdapters::SidekiqAdapter"]

      config.background_worker_threads = 1

      restrict_data(config.data_collection)
      cap = FloodCap.new
      config.before_send = ->(event, hint) { clean(event, hint) if cap.allow?(flood_key(event)) }
    end

    # Every setting is explicit because sentry-ruby 8.0 turns most of them on.
    # Do not add `send_default_pii`: assigning it replaces this whole object.
    def restrict_data(data)
      data.user_info = false
      data.cookies = false
      data.url_query_params = false
      data.http_bodies = []
      data.http_headers.request = Sentry::DataCollection::KeyValueCollection.new(mode: :allow_list, terms: REQUEST_HEADERS)
      data.http_headers.response = false
      data.stack_frame_variables = false
      data.database_query_data = false
      data.queues = false
      data.graphql.document = false
      data.graphql.variables = false
    end

    # "The same error" is the same class raised from the same line of our code.
    def flood_key(event)
      exception = event.exception.values.last
      frame = exception.stacktrace&.frames&.rfind(&:in_app)
      [exception.type, frame&.filename, frame&.lineno]
    end

    # If this raises, Sentry drops the report rather than sending it uncleaned.
    def clean(event, hint)
      values = event.exception.values
      messages = Scrubber.scrub(values.map(&:value), database: database_error?(hint[:exception]))
      values.zip(messages) { |value, message| value.value = message }
      event
    end

    def database_error?(error)
      while error
        return true if error.is_a?(ActiveRecord::StatementInvalid) || error.is_a?(PG::Error)

        error = error.cause
      end
      false
    end
  end
end
