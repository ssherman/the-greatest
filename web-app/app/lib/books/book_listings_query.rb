# frozen_string_literal: true

module Books
  # The lists a book is on, heaviest first. Shared by the API's
  # /books/:slug/lists and the public book page so both order identically:
  # ranked_lists.weight DESC NULLS LAST, lists.name ASC, lists.id ASC.
  #
  # Each row is one of the book's list_items on an active books list and
  # carries a `weight` attribute: the list's weight on the configuration, NULL
  # when the configuration does not feed it. fed_only: true INNER JOINs
  # ranked_lists (only lists the configuration feeds); false LEFT JOINs, so
  # unfed lists come back with a NULL weight. A nil configuration gives every
  # active list with a NULL weight in name order (or nothing when fed_only).
  #
  # preload, not includes: where(lists: ...) references the lists table and
  # joins(:list) is already there, so either one would promote includes to an
  # eager-load JOIN, which clashes with the custom select.
  class BookListingsQuery
    def self.call(book:, ranking_configuration:, fed_only:)
      return ::ListItem.none if ranking_configuration.nil? && fed_only

      relation = ::ListItem.where(listable: book).joins(:list)
        .where(::Books::ListsQuery.active_list_conditions)
        .preload(:list)

      if ranking_configuration.nil?
        return relation
            .select("list_items.*, NULL::integer AS weight")
            .order(Arel.sql("lists.name ASC, lists.id ASC"))
      end

      join_type = fed_only ? "INNER" : "LEFT OUTER"
      relation
        .joins(
          "#{join_type} JOIN ranked_lists ON ranked_lists.list_id = lists.id " \
          "AND ranked_lists.ranking_configuration_id = #{ranking_configuration.id.to_i}"
        )
        .select("list_items.*, ranked_lists.weight AS weight")
        .order(Arel.sql("ranked_lists.weight DESC NULLS LAST, lists.name ASC, lists.id ASC"))
    end

    # The book's lists on the public year rankings, newest year first, then
    # heaviest. Each row carries `year` and `weight` (the list's weight on its
    # year ranking). Kept apart from .call, which is the main ranking's lists:
    # a year list is never fed to the main ranking.
    def self.year_listings(book:)
      ::ListItem.where(listable: book).joins(:list)
        .where(::Books::ListsQuery.active_list_conditions)
        .joins(
          "INNER JOIN ranked_lists ON ranked_lists.list_id = lists.id " \
          "INNER JOIN ranking_configurations ON ranking_configurations.id = ranked_lists.ranking_configuration_id"
        )
        .where(ranking_configurations: {id: ::Books::RankingConfiguration.public_year_rankings.unscope(:order).select(:id)})
        .preload(:list)
        .select("list_items.*, ranking_configurations.year AS year, ranked_lists.weight AS weight")
        .order(Arel.sql("ranking_configurations.year DESC, ranked_lists.weight DESC NULLS LAST, lists.id ASC"))
        .to_a
    end

    # {list_id => item_count} in one grouped query, counting only catalog book
    # items (rows whose listable is a Books::Book that exists and is not a
    # provisional import). A list with no such items has no key; empty input
    # runs no query.
    def self.item_counts(list_ids)
      return {} if list_ids.empty?

      catalog_book_items(::ListItem.where(list_id: list_ids)).group(:list_id).count
    end

    # The one definition of the list items the API serves and counts: rows
    # whose listable is a Books::Book that exists and is not a provisional
    # import (importers can leave listable_id null, write another
    # listable_type, or leave an id whose book is gone). Both a list's
    # item_count and its /items total_count go through it, so they agree.
    def self.catalog_book_items(scope)
      scope.by_listable_type("Books::Book").where(listable_id: ::Books::Book.catalog.select(:id))
    end
  end
end
