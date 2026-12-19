# frozen_string_literal: true

module Books
  # The ranked_lists rows of the public year rankings, for /lists/year-end: the
  # active books lists placed on a year ranking that has lists and ranked books
  # (public_year_rankings). Newest year first, then heaviest, so a year's lists
  # are contiguous and the view can group them. A list on the main ranking, or
  # on a year ranking that is still empty, is not here.
  class YearListsQuery
    def self.call(query: nil)
      scope = ::RankedList
        .joins(:list, :ranking_configuration)
        .where(ranking_configuration_id: ::Books::RankingConfiguration.public_year_rankings.unscope(:order).select(:id))
        .where(::Books::ListsQuery.active_list_conditions)
        .includes(:list, :ranking_configuration)

      scope = scope.where(list_id: ::List.search_text(query).select(:id)) if query.present?

      scope.order(Arel.sql("ranking_configurations.year DESC, ranked_lists.weight DESC NULLS LAST, lists.id ASC"))
    end
  end
end
