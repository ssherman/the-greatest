# frozen_string_literal: true

module Services
  module Books
    module Countries
      # Applies the reviewed region tags in config/books/country_labels.yml (slug => one of
      # western/asian/african/latin_american, or null for untagged) to Books::Country#labels.
      # A dry run (the default) writes nothing; it reports the label changes, the countries
      # the file does not mention (they keep their labels), the file slugs with no country, and
      # the lists the western-canon penalty would start or stop hitting because their western
      # share crosses the weight calculator's threshold.
      class Labels
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        DEFAULT_PATH = Rails.root.join("config/books/country_labels.yml")
        VALID_LABELS = %w[western asian african latin_american].freeze

        def self.call(path: DEFAULT_PATH, apply: false)
          new(path: path, apply: apply).call
        end

        def initialize(path: DEFAULT_PATH, apply: false)
          @path = path
          @apply = apply
        end

        def call
          wanted = (YAML.safe_load_file(@path) || {}).to_h { |slug, label| [slug.to_s, label&.to_s] }
          bad = wanted.reject { |_, label| label.nil? || VALID_LABELS.include?(label) }
          return Result.new(success?: false, data: nil, errors: bad.map { |slug, label| "#{slug}: #{label.inspect} is not a region tag" }) if bad.any?

          countries = ::Books::Country.order(:slug).to_a
          present = countries.map(&:slug)
          changes = countries.filter_map do |country|
            next unless wanted.key?(country.slug)
            to = Array(wanted[country.slug])
            {slug: country.slug, from: country.labels, to: to} if country.labels != to
          end

          data = {
            changes: changes,
            missing_from_file: present - wanted.keys,
            unknown_in_file: wanted.keys - present,
            crossings: crossings(countries, wanted)
          }
          write(countries, changes) if @apply
          Result.new(success?: true, data: data, errors: [])
        end

        private

        def write(countries, changes)
          by_slug = countries.index_by(&:slug)
          ::Books::Country.transaction do
            changes.each { |change| by_slug.fetch(change[:slug]).update!(labels: change[:to]) }
          end
        end

        def crossings(countries, wanted)
          before_ids = countries.select { it.labels.include?("western") }.map(&:id)
          after_ids = countries.select { |c| wanted.key?(c.slug) ? wanted[c.slug] == "western" : c.labels.include?("western") }.map(&:id)
          threshold = ::Rankings::WeightCalculatorV1::PERCENTAGE_WESTERN_THRESHOLD

          penalised_lists.filter_map do |list|
            before = list.percentage_western(western_country_ids: before_ids)
            after = list.percentage_western(western_country_ids: after_ids)
            next if before.nil? || after.nil?
            next if (before >= threshold) == (after >= threshold)
            {list_id: list.id, name: list.name, before: before, after: after}
          end
        end

        # Books lists ranked under a books configuration that carries a percentage_western
        # penalty, minus the location specific lists the penalty exempts.
        def penalised_lists
          config_ids = ::Books::RankingConfiguration
            .joins(:penalties)
            .merge(::Penalty.by_dynamic_type(:percentage_western))
            .select(:id)
          list_ids = ::RankedList.where(ranking_configuration_id: config_ids).select(:list_id)
          ::Books::List.where(id: list_ids).where(location_specific: [false, nil]).order(:id)
        end
      end
    end
  end
end
