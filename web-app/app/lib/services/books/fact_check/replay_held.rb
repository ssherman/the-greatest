# frozen_string_literal: true

module Services
  module Books
    module FactCheck
      # One-off (2026-12-14): writes the corrections the old fact-check rules
      # held for a person (reason held) or refused (reason different_title),
      # from the answers already on the ledger, through today's Decision. No
      # research is redone. A dry run by default; apply: true writes.
      #
      # An entry is skipped when its book is gone, the book has a newer
      # fact-check row (a Re-queue or a merge gave it a later answer, which
      # wins), the field is now protected, or the column no longer holds the
      # entry's old value (a later edit is not ours to overwrite). A written entry is updated in place (applied, the
      # new reason, the stored value, replayed_at), so the Changes page lists it
      # and Revert works on it unchanged. A second run finds nothing to do.
      class ReplayHeld
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)
        Line = Struct.new(:enrichment_id, :book_id, :field, :old, :new, :outcome, :reason, keyword_init: true)

        STUCK_REASONS = %w[held different_title].freeze
        STUCK_PATH = '$.* ? (@.reason == "held" || @.reason == "different_title")'

        def self.call(...)
          new(...).call
        end

        def initialize(apply: false)
          @apply = apply
        end

        def call
          lines = []
          ::Enrichment.where(kind: RecordAnswer::KIND)
            .where("jsonb_path_exists(facts, ?::jsonpath)", STUCK_PATH)
            .find_each do |row|
              FIELDS.each_key do |field|
                next unless stuck?(row.facts[field])

                line = replay(row, field)
                lines << line if line
              end
            end
          written = lines.count { it.outcome != "skipped" }
          Result.new(success?: true, data: {lines: lines, written: written, skipped: lines.size - written}, errors: [])
        end

        private

        attr_reader :apply

        def stuck?(entry)
          entry.is_a?(Hash) && STUCK_REASONS.include?(entry["reason"])
        end

        # One transaction per entry, with the ledger row and the book locked,
        # so a failed save rolls back only that entry.
        def replay(row, field)
          line = nil
          entry = nil
          ::Enrichment.transaction do
            row.lock!
            entry = row.facts[field]
            next unless stuck?(entry)

            line = replay_entry(row, field, entry)
          rescue ActiveRecord::RecordInvalid
            line = line_for(row, field, entry, "skipped", "invalid")
            raise ActiveRecord::Rollback
          end
          line
        end

        def replay_entry(row, field, entry)
          book = ::Books::Book.lock.find_by(id: row.enrichable_id) if row.enrichable_type == "Books::Book"
          return line_for(row, field, entry, "skipped", "book_gone") unless book
          return line_for(row, field, entry, "skipped", "superseded") if superseded?(row)

          column = FIELDS.fetch(field)
          protected_columns = Protection.for(book)
          return line_for(row, field, entry, "skipped", "protected") if protected_columns.include?(column)
          return line_for(row, field, entry, "skipped", "changed_since") if changed_since?(book, field, entry)

          check = {verdict: entry["verdict"], value: entry["value"], confidence: entry["confidence"], sources: entry["sources"]}
          decision = Decision.call(book: book, key: field, check: check, recognized: true, protected_columns: protected_columns)
          return line_for(row, field, entry, "skipped", decision[:reason]) unless decision[:applied]
          return line_for(row, field, entry, "would_write", decision[:reason]) unless apply

          book.update!(column => decision[:write])
          written = entry.merge("applied" => true, "reason" => decision[:reason], "replayed_at" => Time.current.iso8601)
          if field == "original_language"
            written["value"] = decision[:language].name
            written["value_id"] = decision[:language].id
          else
            written["value"] = book.public_send(column)
          end
          attrs = {facts: row.facts.merge(field => written)}
          attrs[:outcome] = :applied if row.nothing_to_apply?
          row.update!(attrs)
          line_for(row, field, written, "written", decision[:reason])
        end

        def superseded?(row)
          ::Enrichment.where(kind: RecordAnswer::KIND, enrichable_type: row.enrichable_type, enrichable_id: row.enrichable_id)
            .where.not(outcome: :failed).where("id > ?", row.id).exists?
        end

        def changed_since?(book, field, entry)
          if field == "original_language"
            book.original_language_id != entry["old_id"]
          else
            book.public_send(FIELDS.fetch(field)) != entry["old"]
          end
        end

        def line_for(row, field, entry, outcome, reason)
          Line.new(enrichment_id: row.id, book_id: row.enrichable_id, field: field, old: entry["old"], new: entry["value"],
            outcome: outcome, reason: reason)
        end
      end
    end
  end
end
