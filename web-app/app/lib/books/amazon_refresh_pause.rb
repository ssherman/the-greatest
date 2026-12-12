module Books
  # A shared pause for the Amazon refresher after Amazon throttles us (HTTP 429).
  # Lives in Rails.cache so the scheduler and every refresh job see it.
  module AmazonRefreshPause
    KEY = "buy_links:amazon_refresh:paused_until"
    DURATION = 10.minutes

    def self.start!
      Rails.cache.write(KEY, DURATION.from_now, expires_in: DURATION)
    end

    # Seconds left on the pause, or nil when not paused.
    def self.remaining
      until_time = Rails.cache.read(KEY)
      return nil unless until_time

      left = until_time - Time.current
      (left > 0) ? left : nil
    end
  end
end
