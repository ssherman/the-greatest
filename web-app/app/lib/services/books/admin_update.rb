# frozen_string_literal: true

module Services
  module Books
    # The one save an admin makes on a book's editable fields. The edit page and
    # the admin API both call it, so the two cannot drift. Callers pass typed
    # values; original_language_id, when present, must name an existing Language.
    #
    # Everything runs in one transaction. Besides saving, it keeps the
    # cleared_fields rows honest: a clearable field that went from present to
    # blank gets a row (enrichment then leaves it blank); a field that is present
    # again loses its row. A settable field a person changed to a value gets a
    # human_set_fields row (the fact-check queue will not overwrite it); one
    # changed to blank loses it. explicit_nulls names clearable fields the caller asked
    # to blank even though they already were, so they get a row too.
    #
    # An agent (via "api") may not blank a year before 1900; see YearClear.
    #
    # attrs is partial on purpose: keys not in it, alternate titles included,
    # are left alone. The alternate_titles key is written through
    # Services::AlternateTitles::Writer; every other key is assigned.
    class AdminUpdate
      Result = Struct.new(:success?, :data, :errors, keyword_init: true)

      def self.call(book:, attrs:, user:, via:, explicit_nulls: [])
        attrs = check_length_fields(book, attrs)
        return invalid(book) if book.errors.any?

        if attrs.key?("first_published_year") && ::ClearedField.blank_value?(attrs["first_published_year"]) &&
            YearClear.refused?(book: book, via: via)
          book.errors.add(:first_published_year, YearClear::MESSAGE)
          return invalid(book)
        end

        persist(record: book, attrs: attrs, user: user, via: via, explicit_nulls: explicit_nulls)
      end

      # Normalises page_range and word_count in attrs and checks the ones that
      # differ from the book's stored values (all non-blank ones, for a new
      # record). Returns the normalised string-keyed attrs; a refusal is left
      # in book.errors, so the caller checks book.errors.any?. Nothing is
      # assigned or written. The admin create action calls this too.
      def self.check_length_fields(book, attrs)
        attrs = normalize_length_fields(attrs.to_h.stringify_keys)
        invalid_length_field?(book, attrs)
        attrs
      end

      PAGE_RANGE_MESSAGE = "must be a number or a range, e.g. 300 or 250-350"
      WORD_COUNT_MESSAGE = "must be a whole number greater than 0"
      INTEGER_MAX = 2_147_483_647
      private_constant :PAGE_RANGE_MESSAGE, :WORD_COUNT_MESSAGE, :INTEGER_MAX

      # Blank becomes nil, a page range is stripped, and a plain-digit word
      # count String becomes an Integer. Anything else is left for validation.
      def self.normalize_length_fields(attrs)
        if attrs.key?("page_range")
          value = attrs["page_range"]
          value = value.strip if value.is_a?(String)
          attrs["page_range"] = value.presence
        end
        if attrs.key?("word_count")
          value = attrs["word_count"]
          value = value.strip if value.is_a?(String)
          value = nil if value.is_a?(String) && value.empty?
          value = value.to_i if value.is_a?(String) && value.match?(/\A-?\d+\z/)
          attrs["word_count"] = value
        end
        attrs
      end
      private_class_method :normalize_length_fields

      # Only a changed value is checked, so a legacy value that is already
      # stored does not block saving some other field.
      def self.invalid_length_field?(book, attrs)
        book.errors.clear
        bad = false
        if attrs.key?("page_range") && attrs["page_range"] != book.page_range
          value = attrs["page_range"]
          if !value.nil? && !(value.is_a?(String) && value.match?(::Books::BookLength::PAGE_RANGE))
            book.errors.add(:page_range, PAGE_RANGE_MESSAGE)
            bad = true
          end
        end
        if attrs.key?("word_count") && attrs["word_count"] != book.word_count
          value = attrs["word_count"]
          if !value.nil? && !(value.is_a?(Integer) && value.between?(1, INTEGER_MAX))
            book.errors.add(:word_count, WORD_COUNT_MESSAGE)
            bad = true
          end
        end
        bad
      end
      private_class_method :invalid_length_field?

      def self.invalid(book)
        Result.new(success?: false, data: {code: :invalid, record: book}, errors: book.errors.full_messages)
      end
      private_class_method :invalid

      # Shared with Services::Books::Authors::AdminUpdate.
      def self.persist(record:, attrs:, user:, via:, explicit_nulls:)
        attrs = attrs.to_h.stringify_keys
        titles = attrs.delete("alternate_titles")
        clearable = ::ClearedField::CLEARABLE.fetch(record.class.name)
        explicit = Array(explicit_nulls).map(&:to_s) & clearable
        before = attrs.keys.index_with { |key| record.public_send(key) }
        before["alternate_titles"] = record.alternate_titles if titles
        before_blank = clearable.index_with { |field| ::ClearedField.blank_value?(record.public_send(field)) }

        result = nil
        record.class.transaction do
          record.assign_attributes(attrs)
          unless record.save
            raise ActiveRecord::Rollback
          end
          if titles
            Services::AlternateTitles::Writer.replace(record: record, titles: titles, source: :admin, user: user)
            record.save! if record.changed?
          end
          clearable.each do |field|
            blank_now = ::ClearedField.blank_value?(record.public_send(field))
            if blank_now && (!before_blank[field] || explicit.include?(field))
              record.cleared_fields.find_or_create_by!(field_name: field) do |row|
                row.cleared_by = user
                row.cleared_via = via
              end
            elsif !blank_now
              record.cleared_fields.where(field_name: field).delete_all
            end
          end
          settable = ::HumanSetField::SETTABLE.fetch(record.class.name, []) & attrs.keys
          settable.each do |field|
            next if before[field] == record.public_send(field)

            if ::ClearedField.blank_value?(record.public_send(field))
              record.human_set_fields.where(field_name: field).delete_all
            else
              row = record.human_set_fields.find_or_initialize_by(field_name: field)
              row.set_by = user
              row.set_via = via
              row.save!
            end
          end
          changed = before.keys.reject { |key| before[key] == record.public_send(key) }
          result = Result.new(success?: true, data: {record: record, changed: changed}, errors: [])
        end

        result || Result.new(success?: false, data: {code: :invalid, record: record}, errors: record.errors.full_messages)
      end
    end
  end
end
