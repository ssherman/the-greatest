# frozen_string_literal: true

module Services
  module Books
    module FactCheck
      # Puts back the value a fact-check write replaced. It goes through
      # AdminUpdate, so the revert is a person's decision and protects the field
      # from the next check. Refused unless the column still holds exactly what
      # the check wrote: a later edit is not ours to undo.
      class Revert
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        def self.call(...)
          new(...).call
        end

        def initialize(enrichment:, field:, user:)
          @enrichment = enrichment
          @field = field.to_s
          @user = user
        end

        def call
          result = nil
          ::Enrichment.transaction do
            enrichment.lock!
            result = revert
            raise ActiveRecord::Rollback unless result.success?
          end
          result
        end

        private

        attr_reader :enrichment, :field, :user

        def revert
          entry = (enrichment.facts || {})[field]
          unless FIELDS.key?(field) && entry.is_a?(Hash) && entry["applied"] == true
            return failure(:not_written, "The check did not write this field.")
          end
          return failure(:already_reverted, "This change was already reverted.") if entry["reverted_at"].present?

          book = enrichment.enrichable
          return failure(:book_gone, "The book no longer exists.") unless book.is_a?(::Books::Book)

          book.lock!
          column = FIELDS.fetch(field)
          language = field == "original_language"
          written = language ? entry["value_id"] : entry["value"]
          old = language ? entry["old_id"] : entry["old"]
          unless book.public_send(column) == written
            return failure(:changed_since, "The #{field.humanize.downcase} has changed since the check wrote it, so it was left alone.")
          end

          update = ::Services::Books::AdminUpdate.call(book: book, attrs: {column => old}, user: user, via: :admin_ui)
          return failure(:invalid, update.errors.to_sentence) unless update.success?

          facts = enrichment.facts.deep_dup
          facts[field] = entry.merge("reverted_at" => Time.current.iso8601, "reverted_by_id" => user.id)
          enrichment.update!(facts: facts)
          Result.new(success?: true, data: {book: book}, errors: [])
        end

        def failure(code, detail)
          Result.new(success?: false, data: nil, errors: [{code: code, detail: detail}])
        end
      end
    end
  end
end
