# frozen_string_literal: true

module Services
  module Lists
    # Reports books lists that look like single-year lists (exactly one 4-digit
    # year in the name) but are not yet tagged with covered_year and still sit
    # on the main ranking, or on no ranking. An admin reads the report and
    # decides; nothing here changes data.
    class YearListCandidates
      YEAR_PATTERN = /(?<!\d)(\d{4})(?!\d|s)/
      FIRST_YEAR = 1970
      # A name that reads like a prize: a person decides whether its year is a covered_year.
      AWARD_LIKE_NAME = /prize|award|medal|winner|shortlist|longlist|finalist/i

      def self.call
        new.call
      end

      def call
        main_id = ::Books::RankingConfiguration.default_primary&.id
        years = FIRST_YEAR..Date.current.year

        candidates = []
        scope.find_each do |list|
          next if list.num_years_covered.to_i > 1

          found = list.name.to_s.scan(YEAR_PATTERN).flatten.map(&:to_i)
          next unless found.size == 1 && years.cover?(found.first)

          ranking_ids = list.ranked_lists.map(&:ranking_configuration_id)
          next unless ranking_ids.empty? || ranking_ids.include?(main_id)

          candidates << {
            id: list.id,
            name: list.name,
            status: list.status,
            year_published: list.year_published,
            yearly_award: list.yearly_award,
            num_years_covered: list.num_years_covered,
            ranking_ids: ranking_ids,
            name_year: found.first
          }
        end
        candidates
      end

      private

      def scope
        ::Books::List
          .where(covered_year: nil, auto_generated_kind: nil)
          .where.not(status: :rejected)
          .includes(:ranked_lists)
      end
    end
  end
end
