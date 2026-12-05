# frozen_string_literal: true

module Services
  module Books
    module FactCheck
      # Answer key => the books_books column it writes.
      FIELDS = {
        "first_published_year" => "first_published_year",
        "original_language" => "original_language_id",
        "title" => "title",
        "subtitle" => "subtitle"
      }.freeze
    end
  end
end
