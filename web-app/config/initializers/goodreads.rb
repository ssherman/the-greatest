# frozen_string_literal: true

# Reads an integer setting from ENV for the Goodreads initializers (this file
# and goodreads_rebuild.rb, which Rails loads after it). A bad value
# (blank, "1,500", "08x") must never stop the app booting, so it falls back to
# the default and says so in the log. Parsed as base 10, so "010" is ten, not eight.
module GoodreadsEnv
  def self.integer(name, default)
    raw = ENV[name]
    return default if raw.nil?

    Integer(raw.strip, 10)
  rescue ArgumentError
    message = "#{name}=#{raw.inspect} is not a whole number; using #{default}"
    Rails.logger ? Rails.logger.warn(message) : warn(message)
    default
  end

  # "1", "true" and "yes" (any case) are on; anything else that is set is off.
  def self.boolean(name, default)
    raw = ENV[name]
    return default if raw.nil?

    %w[1 true yes].include?(raw.strip.downcase)
  end
end

# Goodreads page fetching (Goodreads import spec §6, "Politeness"). Rails
# config, not an admin UI. Measured 2026-10-04 on 22 fetches: 4-8 s each,
# 25-180 KB gzipped.
Rails.application.config.x.goodreads = ActiveSupport::OrderedOptions.new.merge(
  # Seconds from one fetch start to the next: at most 240 an hour. Set
  # GOODREADS_FETCH_INTERVAL to change it without a deploy. The interval bounds
  # the cap: 86,400 / interval is the most fetches a day can hold, 5,760 at 15 s,
  # so raising the cap past that needs a shorter interval too.
  fetch_interval: GoodreadsEnv.integer("GOODREADS_FETCH_INTERVAL", 15),
  # Fetches reserved per UTC day, and the most fetches that may actually start
  # in one UTC day. GOODREADS_DAILY_FETCH_CAP overrides it. 0 stops fetching.
  # Raised from 1,500 on 2026-12-15: 4,015 job fetches in four days, none blocked,
  # and 3.2% Goodreads 503s that were no more common in busy hours.
  daily_fetch_cap: GoodreadsEnv.integer("GOODREADS_DAILY_FETCH_CAP", 3_000),
  # Part of daily_fetch_cap kept for priority turns (a reader adding one book),
  # both in reservations and in actual starts: ordinary turns stop that many
  # starts short of the cap until priority turns have used the slice. GOODREADS_PRIORITY_RESERVED overrides it.
  priority_reserved: GoodreadsEnv.integer("GOODREADS_PRIORITY_RESERVED", 100),
  # How long a block stops every fetch: a 401/403/429, another status the
  # parser cannot read, or a page Goodreads did not title as its own (a
  # challenge). An unreadable Goodreads page does not (GateTurn.after_fetch).
  block_cooldown: 6.hours.to_i,
  # Tries for a fetch that got no answer (Goodreads' 503 page, a timeout)
  # before it counts as one failed day for the editions waiting on the page
  # (NoUsableAnswer). Nothing is created without a page.
  fetch_attempts: 3,
  # Matches a book page, the not-found page and Goodreads' error page alike,
  # so no fetch waits out its timeout (the book-title selector cost 43 s on
  # the other two).
  wait_for_selector: "h1",
  # A search page's h1 arrives with the first streamed chunk, before the
  # results: waiting on it saved the loading skeleton for about 30% of
  # searches (measured 2026-11-10), each read as unparseable. Wait for a
  # result card or the no-results notice instead. A selector that never
  # appears is not an error: the fetcher returns what loaded when the time
  # runs out, and the parser decides.
  search_wait_for_selector: '[data-testid="book-item-title"], [data-testid="no-book-search-results"]',
  fetch_timeout_ms: 30_000
)
