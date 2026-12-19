module Sitemaps
  module Books
    # The public year pages (/rankings/years/<year>): year rankings that have an
    # active list and a ranked book, which is exactly what the page itself serves.
    # Newest year first. No lastmod: a year's ranking changes whenever one of its
    # lists does, and nothing here tracks that.
    class YearRankings
      def key = "year_rankings"

      def count = years.size

      def entries(offset:, limit:)
        years.slice(offset, limit).to_a.map { |year| Entry.new(path: "/rankings/years/#{year}", lastmod: nil) }
      end

      def lastmod = nil

      private

      def years
        @years ||= ::Books::RankingConfiguration.public_year_rankings.pluck(:year)
      end
    end
  end
end
