# frozen_string_literal: true

module RankingConfigurations
  # The daily cap on recalculating a user's ranking configurations, shared by
  # the web refresh action and the API. Both count against ONE counter: the
  # web controller's Rails rate_limit is declared with this scope and name,
  # and the API reads and increments the same cache key. cache_key is exactly
  # what Rails' rate_limit writes (["rate-limit", scope, name, by].compact.join(":")).
  module RefreshCap
    LIMIT = 20
    WINDOW = 24.hours
    SCOPE = "ranking-configurations"
    NAME = "refresh"

    def self.cache_key(user) = ["rate-limit", SCOPE, NAME, user.id].join(":")

    def self.remaining(user, store: Rails.application.config.x.rate_limit_store)
      # read_counter, not read: RedisCacheStore#increment is a raw INCRBY, and
      # a plain read runs that payload through the coder and returns nil, so
      # the cap would always look unused. MemoryStore#read hides this.
      used = store.read_counter(cache_key(user)).to_i
      [LIMIT - used, 0].max
    end
  end
end
