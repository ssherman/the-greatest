# frozen_string_literal: true

module Services
  module Books
    module Countries
      # The reviewed list of countries to fold into another (merge) or remove (delete), read
      # from config/books/country_cleanup.yml. Used by the cleanup, the legacy sync, the public
      # country URLs and CountryLookup's guard test.
      class CleanupMap
        DEFAULT_PATH = Rails.root.join("config/books/country_cleanup.yml")

        attr_reader :merges, :deletions

        def self.load(path = DEFAULT_PATH)
          data = YAML.safe_load_file(path) || {}
          new(merges: data["merge"], deletions: data["delete"])
        end

        def initialize(merges:, deletions:)
          @merges = (merges || {}).to_h { |from, into| [from.to_s, into.to_s] }
          @deletions = (deletions || {}).to_h { |slug, to| [slug.to_s, Array(to).map(&:to_s)] }
          validate!
        end

        def retired?(slug)
          merges.key?(slug.to_s) || deletions.key?(slug.to_s)
        end

        def survivor_slug(slug)
          merges[slug.to_s]
        end

        private

        def validate!
          both = merges.keys & deletions.keys
          raise ArgumentError, "country cleanup map: #{both.join(", ")} is both merged and deleted" if both.any?

          merges.each do |from, into|
            raise ArgumentError, "country cleanup map: #{from} merges into #{into}, which is itself retired" if retired?(into)
          end

          deletions.each do |slug, targets|
            bad = targets.select { |t| deletions.key?(t) }
            raise ArgumentError, "country cleanup map: #{slug} re-links authors to #{bad.join(", ")}, which is itself deleted" if bad.any?
          end
        end
      end
    end
  end
end
