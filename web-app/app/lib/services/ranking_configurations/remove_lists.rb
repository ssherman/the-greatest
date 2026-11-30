# frozen_string_literal: true

# Removes lists from a user-owned ranking configuration in one DELETE. Ids
# not on the configuration are ignored; the configuration is marked stale
# only when something was actually removed.
module Services
  module RankingConfigurations
    class RemoveLists
      Result = Struct.new(:success?, :data, :errors, keyword_init: true)

      def self.call(config:, list_ids:)
        new(config: config, list_ids: list_ids).call
      end

      def initialize(config:, list_ids:)
        @config = config
        @list_ids = Array(list_ids).map { |id| Integer(id.to_s, exception: false) }.compact.uniq
      end

      def call
        removed = 0
        ::RankingConfiguration.transaction do
          removed = config.ranked_lists.where(list_id: list_ids).delete_all
          config.update!(needs_refresh: true) if removed > 0
        end

        Result.new(success?: true, data: {removed: removed}, errors: [])
      end

      private

      attr_reader :config, :list_ids
    end
  end
end
