module Sitemaps
  module Books
    # The public year pages (/rankings/years/<year> and its /lists page): year rankings that have an
    # active list and a ranked book, which is exactly what the page itself serves.
    # Newest year first. No lastmod: a year's ranking changes whenever one of its
    # lists does, and nothing here tracks that.
    class YearRankings
      def key = "year_rankings"

      def count = paths.size

      def entries(offset:, limit:)
        paths.slice(offset, limit).to_a.map { |path| Entry.new(path: path, lastmod: nil) }
      end

      def lastmod = nil

      private

      def paths
        @paths ||= ::Books::RankingConfiguration.public_year_rankings.pluck(:year).flat_map do |year|
          ["/rankings/years/#{year}", "/rankings/years/#{year}/lists"]
        end
      end
    end
  end
end
