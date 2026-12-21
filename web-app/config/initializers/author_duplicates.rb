# frozen_string_literal: true

# Tunables for the author duplicate checks. Rails config, not an admin UI. The scheduler and the
# Goodreads job do nothing unless enabled; the rake commands work either way.
Rails.application.configure do
  config.x.author_duplicates.enabled = %w[1 true].include?(ENV["BOOKS_AUTHOR_DUPLICATE_CHECKS_ENABLED"])
  # The question asked before the books importer says "not in the catalogue" (Books::Book::Finder#second_look).
  # On unless BOOKS_IMPORT_AUTHOR_LIST_CHECK is 0 or false. It makes real AI calls on member imports.
  config.x.author_duplicates.import_check_enabled = %w[0 false].exclude?(ENV["BOOKS_IMPORT_AUTHOR_LIST_CHECK"].to_s.downcase)
  config.x.author_duplicates.low_water = 100
  config.x.author_duplicates.batch_size = 300
end
