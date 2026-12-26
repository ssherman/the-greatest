# frozen_string_literal: true

# Tunables for the author duplicate checks. Rails config, not an admin UI. The scheduler and the
# Goodreads job do nothing unless enabled; the rake commands work either way.
Rails.application.configure do
  config.x.author_duplicates.enabled = %w[1 true].include?(ENV["BOOKS_AUTHOR_DUPLICATE_CHECKS_ENABLED"])
  # The question asked before the books importer says "not in the catalogue" (Books::Book::Finder#second_look).
  # Off unless BOOKS_IMPORT_AUTHOR_LIST_CHECK is 1 or true. Off for good since 2026-12-22: on live imports it
  # took new releases for older books by the same author, and a wrong match has no undo
  # (docs/data-quality/author-duplicate-checks.md). The author check finds the same duplicates afterwards.
  config.x.author_duplicates.import_check_enabled = %w[1 true].include?(ENV["BOOKS_IMPORT_AUTHOR_LIST_CHECK"].to_s.downcase)
  config.x.author_duplicates.low_water = 100
  config.x.author_duplicates.batch_size = 300
end
