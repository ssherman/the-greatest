# frozen_string_literal: true

module Services
  module RankingConfigurations
    # Builds one year's ranking configuration for a domain, fully set up, or
    # returns the one that already exists. Idempotent: the database allows a
    # single unarchived global books ranking per year, so a second call for the
    # same year finds that row and reports `created: false`.
    #
    # Replaces hand-assembly that had already drifted three years running: 2023
    # and 2024 use exponent 1.5 while 2025 uses 3.0, and their penalty sets differ
    # by more than the tuning justifies.
    class CreateYear
      Result = Struct.new(:success?, :data, :errors, keyword_init: true)

      # Inside a single-year configuration every list covers the same one year, so
      # a time-scope penalty fires on everything or nothing and carries no signal
      # either way. All 7 of these were already absent from all three existing year
      # configurations -- the rule was being applied by hand, just never written down.
      EXCLUDED_CATEGORY = "list_time_scope"
      EXCLUDED_DYNAMIC_TYPE = "num_years_covered"

      DEFAULT_PRIMARY_CUTOFF = 100
      # Ranks 101-500. Under the primary configuration's "contains over 500 items"
      # threshold, so a generated overflow list never trips it.
      DEFAULT_SECONDARY_CUTOFF = 400

      def self.call(config_class:, year:)
        new(config_class: config_class, year: year).call
      end

      def initialize(config_class:, year:)
        @config_class = config_class
        @year = year
      end

      def call
        existing = @config_class.year_rankings.find_by(year: @year)
        return found(existing) if existing

        latest = @config_class.year_rankings.order(year: :desc).first
        main = @config_class.default_primary
        source = latest || main
        return failure("#{@config_class.name} has no configuration to copy from.") if source.nil?

        from_latest = latest ? applicable_values(latest) : {}
        from_main = main ? applicable_values(main) : {}
        merged = from_main.merge(from_latest)
        added = (from_main.keys - from_latest.keys).size
        skipped = skipped_count(latest, main)

        new_config = build_configuration(source)

        # PenaltyApplication validates presence of ranking_configuration_id
        # directly (not just the association), and that column is only
        # backfilled on the built children once the parent is actually
        # persisted -- so the parent must be saved first, and the penalty
        # applications attached in a second step, both inside one transaction
        # so a failure on either side leaves nothing behind.
        ActiveRecord::Base.transaction do
          raise ActiveRecord::Rollback unless new_config.save

          merged.each do |penalty_id, value|
            penalty_application = new_config.penalty_applications.build(penalty_id: penalty_id, value: value)
            unless penalty_application.save
              new_config.errors.merge!(penalty_application.errors)
              raise ActiveRecord::Rollback
            end
          end
        end

        unless new_config.persisted?
          return failure("Could not create the #{@year} configuration: #{new_config.errors.full_messages.join(", ")}")
        end

        Result.new(
          success?: true,
          data: {ranking_configuration: new_config, created: true, copied: from_latest.size, added: added, skipped: skipped},
          errors: []
        )
      rescue ActiveRecord::RecordNotUnique
        # A concurrent caller created this year between the lookup and the insert.
        existing = @config_class.year_rankings.find_by(year: @year)
        existing ? found(existing) : raise
      end

      private

      def found(existing)
        Result.new(
          success?: true,
          data: {ranking_configuration: existing, created: false, copied: 0, added: 0, skipped: 0},
          errors: []
        )
      end

      def failure(message)
        Result.new(success?: false, data: nil, errors: [message])
      end

      def build_configuration(source)
        @config_class.new(
          name: "The Best #{source.generated_list_noun} of #{@year}",
          description: "Year-scoped ranking configuration for #{@year} " \
            "#{source.generated_list_noun.downcase}.",
          year: @year,
          global: true,
          primary: false,
          archived: false,
          published_at: nil,
          algorithm_version: source.algorithm_version,
          exponent: source.exponent,
          bonus_pool_percentage: source.bonus_pool_percentage,
          min_list_weight: source.min_list_weight,
          voter_count_full_credit: source.voter_count_full_credit,
          voter_count_curve_exponent: source.voter_count_curve_exponent,
          typical_list_length: source.typical_list_length,
          inherit_penalties: source.inherit_penalties,
          # Forced, not copied. Every list in a year configuration is from that
          # year, so the date penalty has nothing to discriminate -- and cloning
          # from the primary configuration would inherit `true` and penalise a
          # 2026 book for appearing on a 2026 list.
          apply_list_dates_penalty: false,
          max_list_dates_penalty_age: nil,
          max_list_dates_penalty_percentage: nil,
          primary_mapped_list_cutoff_limit:
            source.primary_mapped_list_cutoff_limit || DEFAULT_PRIMARY_CUTOFF,
          secondary_mapped_list_cutoff_limit:
            source.secondary_mapped_list_cutoff_limit || DEFAULT_SECONDARY_CUTOFF
        )
      end

      def applicable_values(config)
        config.penalty_applications.includes(:penalty)
          .reject { |application| excluded?(application.penalty) }
          .to_h { |application| [application.penalty_id, application.value] }
      end

      # The dynamic_type clause is belt-and-braces. Today every penalty carries a
      # category and the one dynamic time penalty is categorised correctly, but
      # `category` is nullable and a penalty created in admin can arrive without one.
      def excluded?(penalty)
        penalty.category == EXCLUDED_CATEGORY || penalty.dynamic_type == EXCLUDED_DYNAMIC_TYPE
      end

      def skipped_count(latest, main)
        [latest, main].compact.flat_map { |config|
          config.penalty_applications.includes(:penalty)
            .select { |application| excluded?(application.penalty) }
            .map(&:penalty_id)
        }.uniq.size
      end
    end
  end
end
