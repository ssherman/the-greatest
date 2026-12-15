# frozen_string_literal: true

module Services
  module Books
    module FactCheck
      # The change list behind the fact check Changes page: one line per field a
      # fact-check ledger row wrote. Only the four field keys make lines; the
      # row's other keys (context, queue_request_id) are inputs, never changes.
      # Nothing is held for a person, so unapplied fields are not listed.
      class Changes
        APPLIED_PATH = "$.* ? (@.applied == true)"

        Line = Struct.new(:enrichment, :field, :old, :new, :confidence, :sources, :reason, :reverted_at, :reverted_by_id, keyword_init: true) do
          def revertable?
            reverted_at.blank?
          end
        end

        # Rows with at least one written field, newest first.
        def self.scope
          ::Enrichment.where(kind: RecordAnswer::KIND)
            .where("jsonb_path_exists(facts, ?::jsonpath)", APPLIED_PATH)
            .order(created_at: :desc, id: :desc)
        end

        def self.lines(enrichment)
          facts = enrichment.facts || {}
          FIELDS.keys.filter_map do |field|
            entry = facts[field]
            next unless entry.is_a?(Hash) && entry["applied"] == true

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
