# frozen_string_literal: true

module Services
  module Books
    module Categories
      # A book is Fiction or Nonfiction, never both (CategoryItem refuses the
      # second label). When something disagrees with the label a book holds -- a
      # merged duplicate, the paid judge, or two labels written by raw SQL -- the
      # book goes to the books.categories enrichment queue, where the web-researched
      # answer settles it (Apply#settle_type).
      #
      # A dispute is asked once: a row resolved for this reason is not opened again,
      # or the same disagreement would send the same book back every day. Re-queue on
      # the admin page still works.
      module TypeDispute
        REASON = "type_conflict"
        KIND = "books.categories"
        NAMES = ::Books::Book::BOOK_TYPE_CATEGORY_NAMES

        class << self
          # @return [Boolean] true when the book is now waiting for research on its type
          def enqueue(book)
            return false if book.provisional? || book.title.blank?

            row = ::EnrichmentRequest.find_by(enrichable: book, kind: KIND)
            return insert(book) if row.nil?
            return false if row.reason == REASON

            if row.pending?
              row.update!(reason: REASON)
              true
            elsif row.done? || row.skipped? || row.failed?
              row.update!(::EnrichmentRequest::REOPEN_RESET.merge(reason: REASON, version: type.version, priority: type.priority_for(book)))
              true
            else
              false # An agent or the apply job holds it.
            end
          end

          def held(book)
            book.category_items.joins(:category).where(categories: {category_type: :genre, name: NAMES}).pluck("categories.name")
          end

          def disputed?(book)
            held(book).size > 1 ||
              ::EnrichmentRequest.where(enrichable: book, kind: KIND, reason: REASON).where.not(status: [:done, :skipped]).exists?
          end

          # How sure a researched answer must be to replace the label a book holds.
          def confidences_for(book) = disputed?(book) ? %w[high medium] : %w[high]

          # The safety net: books holding both labels, and books whose label the paid
          # judge contradicted at high confidence.
          def sweep
            opened = 0
            ::Books::Book.where(id: both_ids).find_each { |book| opened += 1 if enqueue(book) }
            contradicted.each_slice(1_000) do |pairs|
              judged = pairs.to_h
              ::Books::Book.where(id: judged.keys).find_each do |book|
                next if held(book) == [judged[book.id].capitalize]

                opened += 1 if enqueue(book)
              end
            end
            opened
          end

          private

          def type = Services::Books::QueueTypes::Categories

          def insert(book)
            row = {enrichable_type: type.target_class.polymorphic_name, enrichable_id: book.id, kind: KIND,
                   reason: REASON, version: type.version, priority: type.priority_for(book), sources: []}
            ::EnrichmentRequest.insert_all([row], unique_by: Services::EnrichmentQueue::Fill::UNIQUE_INDEX, returning: %w[id]).rows.any?
          end

          def both_ids
            ::CategoryItem.where(item_type: "Books::Book").joins(:category)
              .where(categories: {type: "Books::Category", category_type: :genre, name: NAMES})
              .group(:item_id).having("COUNT(*) > 1").pluck(:item_id)
          end

          def contradicted
            ::Enrichment.where(enrichable_type: "Books::Book", kind: KIND)
              .where("facts->'apply'->'type'->>'reason' = 'type_conflict' AND facts->'apply'->'type'->>'confidence' = 'high'")
              .order(:id).pluck(:enrichable_id, Arel.sql("facts->'apply'->'type'->>'judged'"))
          end
        end
      end
    end
  end
end
