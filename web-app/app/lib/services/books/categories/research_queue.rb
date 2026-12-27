# frozen_string_literal: true

module Services
  module Books
    module Categories
      # Puts one book in the books.categories enrichment queue because its labels
      # need a researched answer, whether or not it lacks a genre: a disputed
      # Fiction/Nonfiction label (TypeDispute) or the label audit (RecordAnswer).
      #
      # A book is asked once per reason: a row that carries the reason is never
      # opened again here, or the same doubt would send the book back every run.
      # Re-queue on the admin page still works and keeps the reason.
      module ResearchQueue
        KIND = "books.categories"
        TYPE_CONFLICT = "type_conflict"
        AUDIT = "audit"
        REASONS = [TYPE_CONFLICT, AUDIT].freeze

        class << self
          # @return [Boolean] true when the book is now waiting for this research
          def enqueue(book, reason:)
            return false if book.provisional? || book.title.blank?

            row = ::EnrichmentRequest.find_by(enrichable: book, kind: KIND)
            return insert(book, reason) if row.nil?
            return false if row.reason == reason

            if row.pending?
              # A dispute outranks an audit: it lets a medium answer settle the type.
              row.update!(reason: reason) unless row.reason == TYPE_CONFLICT
              true
            elsif row.done? || row.skipped? || row.failed?
              row.update!(::EnrichmentRequest::REOPEN_RESET.merge(reason: reason, version: type.version, priority: type.priority_for(book)))
              true
            else
              false # An agent or the apply job holds it.
            end
          end

          def waiting?(book, reasons: REASONS)
            ::EnrichmentRequest.where(enrichable: book, kind: KIND, reason: reasons).where.not(status: [:done, :skipped]).exists?
          end

          private

          def type = Services::Books::QueueTypes::Categories

          def insert(book, reason)
            row = {enrichable_type: type.target_class.polymorphic_name, enrichable_id: book.id, kind: KIND,
                   reason: reason, version: type.version, priority: type.priority_for(book), sources: []}
            ::EnrichmentRequest.insert_all([row], unique_by: Services::EnrichmentQueue::Fill::UNIQUE_INDEX, returning: %w[id]).rows.any?
          end
        end
      end
    end
  end
end
