# frozen_string_literal: true

# Puts a books list on the ranking its covered_year names: that year's ranking,
# or the main ranking when covered_year is nil. Every other placement the list
# holds on the main ranking or on a year ranking is removed, so a list never
# counts on two of them. Placements on custom rankings are left alone.
#
# Callers invoke it after covered_year changed and was saved, inside their own
# transaction. `previous_year` is the old value; it is kept in the signature so
# callers state what changed, and the sweep does not depend on it.
#
# The refresh request waits for the outermost commit, so a rolled-back caller
# never enqueues one. Every year ranking whose list set changed is refreshed
# (active lists only); the main ranking never is.
module Services
  module Lists
    class PlaceByYear
      Result = Struct.new(:success?, :data, :errors, keyword_init: true)

      def self.call(list:, previous_year:)
        new(list: list, previous_year: previous_year).call
      end

      # previous_year is unused: the sweep removes the list from every year
      # ranking but the target, so it never needs to know which one it left.
      def initialize(list:, previous_year:)
        @list = list
        @previous_year = previous_year
      end

      def call
        changed_ids = []
        year_ranking = nil
        main = ::Books::RankingConfiguration.default_primary

        if @list.covered_year.present?
          year_ranking = ::Books::RankingConfiguration.year_ranking_for(@list.covered_year)
          return Result.new(success?: false, data: nil, errors: ["No year ranking for #{@list.covered_year}"]) unless year_ranking
        end

        ActiveRecord::Base.transaction(requires_new: true) do
          target = @list.covered_year.present? ? year_ranking : main

          stale_ids = ::Books::RankingConfiguration.year_rankings.pluck(:id)
          stale_ids << main.id if main
          stale_ids -= [target&.id]

          RankedList.where(list_id: @list.id, ranking_configuration_id: stale_ids).find_each do |ranked_list|
            changed_ids << ranked_list.ranking_configuration_id
            ranked_list.destroy!
          end

          if target
            placement = RankedList.find_or_create_by!(list: @list, ranking_configuration: target)
            changed_ids << target.id if placement.previously_new_record?
          end
        end

        request_refresh(changed_ids.uniq - [main&.id])

        Result.new(success?: true, data: {ranking_configuration_ids: changed_ids.uniq, year_ranking: year_ranking}, errors: [])
      end

      private

      # Every year ranking whose list set changed, the one the list left as well
      # as the one it joined, so neither keeps stale ranked_items.
      def request_refresh(ranking_ids)
        return if ranking_ids.empty? || !@list.active?

        ActiveRecord.after_all_transactions_commit do
          ::Books::RankingConfiguration.where(id: ranking_ids).find_each do |config|
            Services::RankingConfigurations::RequestRefresh.call(config: config)
          end
        end
      end
    end
  end
end
