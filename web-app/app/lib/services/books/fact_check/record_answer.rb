# frozen_string_literal: true

module Services
  module Books
    module FactCheck
      # Applies one fact-check answer to a book and records the ledger row.
      # This is the only code that overwrites a stored fact. It writes the
      # columns directly (never through AdminUpdate, which would record the
      # write as a person's edit) and keeps the slug and alternate titles.
      #
      # Each field's decision is Decision's: the agent's corrected verdict at
      # high or medium confidence is written (a stored value needs a URL
      # source), low is not, and nothing is held for a person.
      class RecordAnswer
        KIND = "books.fact_check"

        def self.call(...)
          new(...).call
        end

        def initialize(book:, answer:, citations:, extra_facts: {})
          @book = book
          @answer = answer
          @citations = citations
          @extra_facts = extra_facts
        end

        def call
          recognized = answer[:recognized] != false

          # One transaction: the ledger is the only copy of the overwritten
          # value, so a failed insert must roll the write back. The row is
          # locked and reloaded first, so protection and the stored values
          # are read after any person's edit or revert has committed.
          ::Books::Book.transaction do
            book.lock!
            protected_columns = Protection.for(book)
            ledger = {}
            writes = {}

            FIELDS.each do |key, column|
              check = (answer[:fields] || {})[key.to_sym] || {}
              decision = Decision.call(book: book, key: key, check: check, recognized: recognized, protected_columns: protected_columns)
              writes[column] = decision[:write] if decision[:applied]
              ledger[key] = entry_for(key, check, decision)
            end

            if writes.any?
              book.assign_attributes(writes)
              book.save!
              # Record what is stored (the model normalizes on save), so a
              # revert can compare the column with this value.
              FIELDS.each do |key, column|
                next unless ledger[key]["applied"]
                next if key == "original_language"

                ledger[key]["value"] = book.public_send(column)
              end
            end

            book.enrichments.create!(
              kind: KIND, mode: :agent, provider: "agent", model: nil,
              outcome: outcome(recognized, writes),
              recognized: recognized,
              confidence: nil,
              facts: ledger.merge(extra_facts.to_h.stringify_keys),
              citations: citations
            )
          end
        end

        private

        attr_reader :book, :answer, :citations, :extra_facts

        # Called before the book is saved, so "old" is still the stored value.
        def entry_for(key, check, decision)
          entry = {
            "old" => (key == "original_language") ? book.original_language&.name : book.public_send(FIELDS.fetch(key)),
            "value" => check[:value],
            "verdict" => check[:verdict].nil? ? nil : normalized(check[:verdict]),
            "confidence" => check[:confidence].nil? ? nil : normalized(check[:confidence]),
            "sources" => Array(check[:sources]),
            "applied" => decision[:applied],
            "reason" => decision[:reason]
          }
          if key == "original_language"
            language = decision[:language]
            entry["value"] = language.name if language
            entry["old_id"] = book.original_language_id
            entry["value_id"] = language&.id
          end
          entry
        end

        def normalized(value)
          value.to_s.strip.downcase
        end

        def outcome(recognized, writes)
          return :unrecognized unless recognized

          writes.any? ? :applied : :nothing_to_apply
        end
      end
    end
  end
end
