# frozen_string_literal: true

# Turns "changes on top of a base" into the COMPLETE penalty map that Create
# and Save accept ({"<id>" => {"enabled" => true, "value" => Integer}}, where
# a missing key means off). The web form always submits the complete map; the
# API submits only what changed, so this fills in the rest from the base.
#
# Pure: no DB, and no validation. The caller checks ids against the catalogue
# and values against 0..100 before calling. Rules:
# - keys are normalised to strings, values to Integer
# - an id absent from changes keeps its base value
# - a change with "enabled" absent and "value" present means on with that value
# - a change with "enabled" falsy (false, "0", "false") turns the penalty off
# - "enabled" true without a value keeps the base value (nil if it was off)
module Services
  module RankingConfigurations
    module PenaltyChanges
      def self.merge(base:, changes:)
        merged = base.to_h { |id, value| [id.to_s, value.to_i] }

        changes.each do |id, change|
          id = id.to_s
          enabled = change["enabled"]
          has_value = !change["value"].nil?

          if enabled.nil? ? !has_value : !ActiveModel::Type::Boolean.new.cast(enabled)
            merged.delete(id)
          else
            value = has_value ? change["value"].to_i : merged[id]
            merged[id] = value
          end
        end

        merged.transform_values { |value| {"enabled" => true, "value" => value} }
      end
    end
  end
end
