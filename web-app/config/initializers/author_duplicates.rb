# frozen_string_literal: true

# Tunables for the author duplicate checks. Rails config, not an admin UI. The scheduler and the
# Goodreads job do nothing unless enabled; the rake commands work either way.
Rails.application.configure do
  config.x.author_duplicates.enabled = %w[1 true].include?(ENV["BOOKS_AUTHOR_DUPLICATE_CHECKS_ENABLED"])
  config.x.author_duplicates.low_water = 100
  config.x.author_duplicates.batch_size = 300
end
