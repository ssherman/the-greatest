# frozen_string_literal: true

module Services
  module Books
    # Whether a caller may blank a book's first published year. A book with no
    # year takes the largest new-book penalty (ItemRankings::DatePenalty), so an
    # agent blanking an old book's uncertain date drops it hundreds of places:
    # on 2026-12-28 The Bible went from #23 to #282 that way.
    #
    # The API (every agent) may not blank a year before MODERN_FROM: those are
    # estimates by nature, and a better estimate can always be written instead.
    # A modern book's wrong year can still be blanked when no source gives the
    # right one. A person on the admin pages may blank any year.
    module YearClear
      MODERN_FROM = 1900
      MESSAGE = "cannot be cleared for a book from before #{MODERN_FROM}: a book with no year is ranked as if it were new. " \
        "Send your best estimate of the year instead (a negative number for BCE)"

      def self.refused?(book:, via:)
        via.to_s == "api" && book.first_published_year.present? && book.first_published_year < MODERN_FROM
      end
    end
  end
end
