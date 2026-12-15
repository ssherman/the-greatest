# frozen_string_literal: true

module Services
  module BooksMigration
    # legacy country id => survivor country id (a country the cleanup map merged) or :drop (a
    # deleted one). Legacy still has the retired countries, so every sync-mode migrator that
    # carries country ids (book links, saved searches) maps them through this table instead of
    # re-creating what the cleanup removed. The table goes with the sync and retires at cutover.
    # Legacy ids are matched by slug, so a drifted slug maps nothing.
    class RetiredCountryRemap
      def self.build(map: Services::Books::Countries::CleanupMap.load)
        new(map: map).build
      end

      def initialize(map:)
        @map = map
      end

      def build
        survivors = ::Books::Country.where(slug: @map.merges.values.uniq).pluck(:slug, :id).to_h
        legacy_country_slugs(@map.merges.keys + @map.deletions.keys).to_h do |legacy_id, slug|
          [legacy_id, survivors[@map.survivor_slug(slug)] || :drop]
        end
      end

      private

      def legacy_country_slugs(slugs)
        LegacyBooks::Country.where(slug: slugs).pluck(:id, :slug).to_h
      end
    end
  end
end
