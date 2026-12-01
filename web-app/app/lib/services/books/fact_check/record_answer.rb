# frozen_string_literal: true

module Services
  module Books
    module FactCheck
      # Applies one fact-check answer to a book and records the ledger row.
      # This is the only code that overwrites a stored fact. It writes the
      # columns directly (never through AdminUpdate, which would record the
      # write as a person's edit) and keeps the slug and alternate titles.
      #
      # Decision per field, first match wins: unrecognized, human_set,
      # invalid verdict, confirmed/unsure, invalid value, no_match (language),
      # unchanged, different_title, in_title, filled (blank stored value,
      # high or medium), corrected (high, with a source), held.
      class RecordAnswer
        KIND = "books.fact_check"
        VERDICTS = %w[confirmed corrected unsure].freeze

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
              decision = decide(key, column, check, recognized, protected_columns)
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

        def decide(key, column, check, recognized, protected_columns)
          return skip("unrecognized") unless recognized
          return skip("human_set") if protected_columns.include?(column)

          verdict = normalized(check[:verdict])
          return skip("invalid") unless VERDICTS.include?(verdict)
          return skip(verdict) unless verdict == "corrected"

          value = check[:value]
          return skip("invalid") unless valid_value?(key, value)

          value = value.strip if value.is_a?(String)
          value = stored_form_of_title(value) if key == "title"
          language = nil
          if key == "original_language"
            language = Language.where("lower(name) = ?", value.strip.downcase).first
            return skip("no_match") unless language
            value = language.id
          end

          stored = book.public_send(column)
          return skip("unchanged", language) if stored == value || (stored.blank? && value.blank?)
          return skip("different_title") if key == "title" && !Titles::Compare.same?(stored, value)
          return skip("in_title") if key == "subtitle" && !value.nil? && Titles::Compare.subtitle_in_title?(book.title, value)

          confidence = normalized(check[:confidence])
          if stored.blank?
            return write(value, "filled", language) if %w[high medium].include?(confidence)
          elsif confidence == "high" && Array(check[:sources]).any? { |s| source?(s) }
            return write(value, "corrected", language)
          end
          skip("held", language)
        end

        # The title as the model would store it (its before_validation
        # normalization), so a quote-style change is not a change.
        def stored_form_of_title(value)
          ::Books::Book.new(title: value).tap(&:valid?).title
        end

        def normalized(value)
          value.to_s.strip.downcase
        end

        def source?(value)
          value.is_a?(String) && value.strip.match?(%r{\Ahttps?://\S+\z}i)
        end

        def valid_value?(key, value)
          case key
          when "first_published_year" then value.is_a?(Integer) && value <= Date.current.year + 1
          when "original_language", "title" then value.is_a?(String) && value.strip.present?
          when "subtitle" then value.nil? || (value.is_a?(String) && value.strip.present?)
          end
        end

        def skip(reason, language = nil)
          {applied: false, reason: reason, language: language}
        end

        def write(value, reason, language)
          {applied: true, write: value, reason: reason, language: language}
        end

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

        def outcome(recognized, writes)
          return :unrecognized unless recognized

          writes.any? ? :applied : :nothing_to_apply
        end
      end
    end
  end
end
