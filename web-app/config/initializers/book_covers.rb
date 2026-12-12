# frozen_string_literal: true

# Tunables for the book cover sweep. Rails config, not an admin UI. Spec:
# docs/superpowers/specs/2026-12-02-book-cover-enrichment-design.md.
Rails.application.configure do
  # On in production unless BOOKS_COVER_SWEEP_ENABLED is 0 or false; off elsewhere unless it is
  # 1 or true. `books:covers:sweep[pause]` / `[resume]` stop and start it without a deploy
  # (Services::Books::Covers::Sweep::Switch).
  sweep_env = ENV["BOOKS_COVER_SWEEP_ENABLED"].to_s.strip.downcase
  config.x.book_covers.sweep_enabled = Rails.env.production? ? !%w[0 false].include?(sweep_env) : %w[1 true].include?(sweep_env)
  config.x.book_covers.sweep_batch_size = 50
  config.x.book_covers.sweep_low_water = 10
  config.x.book_covers.sweep_daily_goodreads_fetches = ENV.fetch("BOOKS_COVER_SWEEP_GOODREADS_DAILY", "1000").to_i
  # An unranked book is swept only once this many readers have it on a list.
  config.x.book_covers.sweep_min_user_list_users = 1
  # At most this many sweep books hold a reservation in the Goodreads line at once, so
  # the sweep cannot take every ordinary turn the gate allows in a day.
  config.x.book_covers.sweep_max_waiting_fetches = 3
  # Books waiting for a fetch slot or the day's budget are parked, not scheduled; no new
  # books are handed out while this many are parked.
  config.x.book_covers.sweep_max_parked = 50
  # A fetch that gets no answer (fetcher down, Goodreads unavailable) is tried again
  # an hour later, this many times in all.
  config.x.book_covers.sweep_fetch_attempts = 3
  config.x.book_covers.in_flight_ttl = 1.day
end
