# frozen_string_literal: true

module Actions
  module Admin
    # Builds the next year's ranking configuration for a domain, fully set up.
    #
    # Replaces hand-assembly that had already drifted three years running: 2023
    # and 2024 use exponent 1.5 while 2025 uses 3.0, and their penalty sets differ
    # by more than the tuning justifies.
    class CreateNextYearConfiguration < Actions::Admin::BaseAction
      def self.name
        "Create Next Year's Configuration"
      end

      def self.message
        "Create the next year's configuration, copying settings and penalties forward."
      end

      def self.visible?(context = {})
        context[:view] == :show
      end

      def call
        return error("This action can only be performed on a single configuration.") if models.count != 1

        config = models.first
        return error("#{config.class.name} does not support year rollups.") unless config.supports_year_rollups?

        config_class = config.class
        previous = config_class.year_rankings.order(year: :desc).first
        main = config_class.default_primary

        return error("#{config_class.name} has no configuration to copy from.") if (previous || main).nil?

        target_year = previous ? previous.year + 1 : Date.current.year

        result = Services::RankingConfigurations::CreateYear.call(config_class: config_class, year: target_year)
        return error(result.errors.to_sentence) unless result.success?

        new_config = result.data[:ranking_configuration]
        copied = result.data[:copied]
        added = result.data[:added]
        skipped = result.data[:skipped]

        succeed(
          "Created #{new_config.name}: #{copied} penalties copied forward, " \
            "#{added} added from #{main&.name || "the primary configuration"}, " \
            "#{skipped} time-scope penalties skipped. " \
            "Attach this year's lists to it, then generate.",
          data: {
            ranking_configuration: new_config,
            copied: copied,
            added: added,
            skipped: skipped
          }
        )
      end
    end
  end
end
