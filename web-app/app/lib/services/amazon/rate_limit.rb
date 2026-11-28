# frozen_string_literal: true

module Services
  module Amazon
    # One limiter for every Amazon Creators API call. The quota belongs to a
    # single Associates account shared by books, music and games, so the key is
    # global. Disabled (no-op) when config.x.amazon.requests_per_second is nil,
    # which is how tests avoid Redis.
    module RateLimit
      KEY = "amazon:creators_api"

      def self.acquire!(redis: nil)
        rps = Rails.application.config.x.amazon.requests_per_second
        return if rps.nil?
        if rps <= 0
          warn_disabled_once(rps)
          return
        end

        limit = [rps.ceil, 1].max
        ::DistributedRateLimiter.new(key: KEY, limit: limit, window: limit / rps.to_f, redis: redis).acquire!
        nil
      end

      # A zero, blank or negative AMAZON_REQUESTS_PER_SECOND would make the window
      # infinite and break every Amazon call on live sites, so it disables the limiter.
      def self.warn_disabled_once(rps)
        return if @warned
        @warned = true
        Rails.logger.warn("[Amazon::RateLimit] requests_per_second=#{rps} is not positive; rate limiter disabled")
      end
      private_class_method :warn_disabled_once
    end
  end
end
