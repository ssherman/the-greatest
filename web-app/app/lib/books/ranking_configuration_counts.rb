# frozen_string_literal: true

module Books
  # {id => {item_count:, list_count:}} in two grouped queries whatever the
  # number of ids, and none at all for an empty list. list_count filters on
  # Books::ListsQuery's own predicate, so it equals the lists sub-collection's
  # total_count.
  class RankingConfigurationCounts
    def self.call(ids)
      return {} if ids.empty?

      items = ::RankedItem.where(ranking_configuration_id: ids, item_type: "Books::Book").where.not(rank: nil)
        .group(:ranking_configuration_id).count
      lists = ::RankedList.where(ranking_configuration_id: ids).joins(:list)
        .where(::Books::ListsQuery.active_list_conditions)
        .group(:ranking_configuration_id).count

      ids.index_with { |id| {item_count: items.fetch(id, 0), list_count: lists.fetch(id, 0)} }
    end
  end
end
