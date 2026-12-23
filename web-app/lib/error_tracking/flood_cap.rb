# frozen_string_literal: true

module ErrorTracking
  # Limits how many reports one process sends in an hour, so an outage cannot use
  # up the month's Sentry quota. In memory on purpose: it has to work when Redis
  # is the thing that is down. Production runs five web processes, so the
  # account-wide ceiling is five times these numbers.
  class FloodCap
    SAME_ERROR_PER_HOUR = 30
    ALL_ERRORS_PER_HOUR = 200
    WINDOW = 3600

    def initialize(clock: -> { Time.now })
      @clock = clock
      @mutex = Mutex.new
      @window_started_at = nil
    end

    def allow?(key)
      @mutex.synchronize do
        start_window_if_due
        next false if @total >= ALL_ERRORS_PER_HOUR || @counts[key] >= SAME_ERROR_PER_HOUR

        @counts[key] += 1
        @total += 1
        true
      end
    end

    private

    def start_window_if_due
      now = @clock.call
      return if @window_started_at && now - @window_started_at < WINDOW

      @window_started_at = now
      @counts = Hash.new(0)
      @total = 0
    end
  end
end
