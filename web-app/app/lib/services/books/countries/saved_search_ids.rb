# frozen_string_literal: true

module Services
  module Books
    module Countries
      # Saved searches store country ids in criteria (included_country_ids, excluded_country_ids),
      # as integers or strings. A retired country's id left there silently breaks the search.
      # Rewrites the id to `into_id` (merge) or drops it (into_id nil, delete), deduping and
      # keeping each stored element's type. `count` reports how many searches would change.
      module SavedSearchIds
        KEYS = %w[included_country_ids excluded_country_ids].freeze

        def self.count(country_id)
          scope(country_id).count
        end

        def self.rewrite(from_id, into_id = nil)
          changed = 0
          scope(from_id).find_each do |search|
            criteria = (search.criteria || {}).dup
            KEYS.each do |key|
              next unless criteria[key].is_a?(Array)
              criteria[key] = remap(criteria[key], from_id, into_id)
            end
            next if criteria == search.criteria

            search.update_column(:criteria, criteria)
            changed += 1
          end
          changed
        end

        def self.scope(country_id)
          clauses = KEYS.map { "criteria->'#{it}' @> ?::jsonb OR criteria->'#{it}' @> ?::jsonb" }
          binds = KEYS.flat_map { [[country_id].to_json, [country_id.to_s].to_json] }
          ::Books::SavedSearch.where(clauses.join(" OR "), *binds)
        end

        def self.remap(values, from_id, into_id)
          seen = Set.new
          values.filter_map do |v|
            id = Integer(v.to_s, 10, exception: false)
            if id == from_id
              next if into_id.nil?
              id = into_id
              v = v.is_a?(String) ? id.to_s : id
            end
            next if id && !seen.add?(id)
            v
          end
        end
        private_class_method :scope, :remap
      end
    end
  end
end
