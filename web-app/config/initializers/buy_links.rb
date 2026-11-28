# frozen_string_literal: true

# Tunables for affiliate buy links (Amazon + Bookshop.org). Rails config, not an
# admin UI. Spec: docs/superpowers/specs/2026-11-28-affiliate-buy-links-design.md.
Rails.application.configure do
  config.x.buy_links.bookshop_affiliate_id = "105133"
  config.x.buy_links.books_refresh_enabled = %w[1 true].include?(ENV["BOOKS_AMAZON_REFRESH_ENABLED"])
  config.x.buy_links.bookshop_checks_enabled = %w[1 true].include?(ENV["BOOKS_BOOKSHOP_CHECKS_ENABLED"])
  config.x.buy_links.refresh_interval = 90.days
  config.x.buy_links.bookshop_recheck_interval = 90.days
  config.x.buy_links.scheduler_low_water = 10
  config.x.buy_links.scheduler_batch_size = 50
  config.x.buy_links.refresh_books_per_minute = 20
  config.x.buy_links.card_line_enabled = true
  # Books enriched before this are due, so the first pass also covers the
  # October and November books.
  # Parsed after initialization because app/lib is not autoloadable yet here.
  config.x.buy_links.first_pass_cutoff = nil
  config.after_initialize do
    config.x.buy_links.first_pass_cutoff = BuyLinks::Config.parse_cutoff(ENV["BOOKS_AMAZON_FIRST_PASS_CUTOFF"])
  end

  # nil disables the limiter (tests must never reach Redis).
  config.x.amazon.requests_per_second =
    Rails.env.test? ? nil : ENV.fetch("AMAZON_REQUESTS_PER_SECOND", "1").to_f
end
