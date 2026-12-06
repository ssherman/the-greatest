# frozen_string_literal: true

module Services
  module Books
    module FactCheck
      # Columns a person has set or cleared on a book, which a fact check must
      # not overwrite: ClearedField rows, HumanSetField rows, and applied
      # reader corrections (any value, blank or not).
      class Protection
        def self.for(book)
          corrected = CorrectionField.applied
            .joins(:correction)
            .where(corrections: {correctable_type: "Books::Book", correctable_id: book.id})
            .pluck(:field_name)

          (corrected + book.cleared_fields.pluck(:field_name) + book.human_set_fields.pluck(:field_name))
            .to_set
            .intersection(FIELDS.values)
        end
      end
    end
  end
end
