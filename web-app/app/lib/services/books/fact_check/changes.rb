# frozen_string_literal: true

module Services
  module Books
    module FactCheck
      # The change list behind the fact check Changes page: one line per field a
      # fact-check ledger row wrote ("written") or held ("held"). Only the four
      # field keys make lines; the row's other keys (context, queue_request_id)
      # are inputs, never changes.
      class Changes
        FILTERS = %w[written held].freeze

        Line = Struct.new(:enrichment, :field, :old, :new, :confidence, :sources, :reason, :reverted_at, :reverted_by_id, keyword_init: true) do
          def revertable?
            reason != "held" && reverted_at.blank?
          end
        end

        # Rows with at least one such field, newest first.
        def self.scope(filter)
          predicate = (filter.to_s == "held") ? '$.* ? (@.reason == "held")' : "$.* ? (@.applied == true)"
          ::Enrichment.where(kind: RecordAnswer::KIND)
            .where("jsonb_path_exists(facts, ?::jsonpath)", predicate)
            .order(created_at: :desc, id: :desc)
        end

        def self.lines(enrichment, filter)
          held = filter.to_s == "held"
          facts = enrichment.facts || {}
          FIELDS.keys.filter_map do |field|
            entry = facts[field]
            next unless entry.is_a?(Hash)
            next unless held ? entry["reason"] == "held" : entry["applied"] == true

            Line.new(
              enrichment: enrichment, field: field, old: entry["old"], new: entry["value"],
              confidence: entry["confidence"], sources: Array(entry["sources"]), reason: entry["reason"],
              reverted_at: entry["reverted_at"], reverted_by_id: entry["reverted_by_id"]
            )
          end
        end
      end
    end
  end
end
