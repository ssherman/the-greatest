module Sitemaps
  # Active lists that have a ranked_lists row in the primary ranking
  # configuration of one RC class. Ordered by id; empty when there is no primary RC.
  # include_public_years (books only) adds the lists on the public year rankings,
  # which have their own list pages and are served at /lists/<id> too.
  class RankedLists
    def initialize(key:, list_class:, ranking_configuration_class:, path_prefix:, include_public_years: false)
      @key = key
      @list_class = list_class
      @ranking_configuration_class = ranking_configuration_class
      @path_prefix = path_prefix
      @include_public_years = include_public_years
    end

    attr_reader :key

    def count = relation.count

    def entries(offset:, limit:)
      relation.offset(offset).limit(limit).pluck(:id, :updated_at).map do |id, updated_at|
        Entry.new(path: "#{@path_prefix}#{id}", lastmod: updated_at)
      end
    end

    def lastmod = relation.maximum("#{@list_class.table_name}.updated_at")

    private

    def relation
      rc = @ranking_configuration_class.default_primary
      return @list_class.none unless rc || @include_public_years

      ids = rc ? rc.ranked_lists.select(:list_id) : ::RankedList.none.select(:list_id)
      active = @list_class.where(status: :active)
      scope = active.where(id: ids)
      scope = scope.or(active.where(id: year_list_ids)) if @include_public_years

      scope.reorder("#{@list_class.table_name}.id")
    end

    def year_list_ids
      ::RankedList.where(
        ranking_configuration_id: @ranking_configuration_class.public_year_rankings.unscope(:order).select(:id)
      ).select(:list_id)
    end
  end
end
