# frozen_string_literal: true

module Services
  module Books
    module FactCheck
      # Whether one field of a fact-check answer is written, and why: the
      # agent's verdict is the decision. Shared by RecordAnswer and the
      # one-off ReplayHeld. Reads the book's current values; writes nothing.
      #
      # First match wins: unrecognized, human_set, invalid verdict,
      # confirmed/unsure, invalid value, no_match (language), unchanged,
      # in_title, low_confidence (anything but high or medium), filled (blank
      # stored value), corrected (stored value, with a URL source), no_source.
      #
      # Returns {applied:, write:, reason:, language:}; write is the column
      # value (the language id for original_language), present when applied.
      class Decision
        VERDICTS = %w[confirmed corrected unsure].freeze
        CONFIDENT = %w[high medium].freeze

        def self.call(...)
          new(...).call
        end

        def initialize(book:, key:, check:, recognized:, protected_columns:)
          @book = book
          @key = key
          @check = check || {}
          @recognized = recognized
          @protected_columns = protected_columns
        end

        def call
          column = FIELDS.fetch(key)
          return skip("unrecognized") unless recognized
          return skip("human_set") if protected_columns.include?(column)

          verdict = normalized(check[:verdict])
          return skip("invalid") unless VERDICTS.include?(verdict)
          return skip(verdict) unless verdict == "corrected"

          value = check[:value]
          return skip("invalid") unless valid_value?(value)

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
          return skip("in_title") if key == "subtitle" && !value.nil? && Titles::Compare.subtitle_in_title?(book.title, value)
          return skip("low_confidence", language) unless CONFIDENT.include?(normalized(check[:confidence]))
          return write(value, "filled", language) if stored.blank?
          return write(value, "corrected", language) if Array(check[:sources]).any? { |s| source?(s) }

          skip("no_source", language)
        end

        private

        attr_reader :book, :key, :check, :recognized, :protected_columns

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

        def valid_value?(value)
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
      end
    end
  end
end
