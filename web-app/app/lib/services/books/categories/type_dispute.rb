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
      # A dispute is asked once (see ResearchQueue).
      module TypeDispute
        REASON = ResearchQueue::TYPE_CONFLICT
        KIND = ResearchQueue::KIND
        NAMES = ::Books::Book::BOOK_TYPE_CATEGORY_NAMES

        class << self
          # @return [Boolean] true when the book is now waiting for research on its type
          def enqueue(book) = ResearchQueue.enqueue(book, reason: REASON)

          def held(book)
            book.category_items.joins(:category).where(categories: {category_type: :genre, name: NAMES}).pluck("categories.name")
          end

          def disputed?(book)
            held(book).size > 1 || ResearchQueue.waiting?(book, reasons: REASON)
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

          def both_ids
            ::CategoryItem.where(item_type: "Books::Book").joins(:category)
              .where(categories: {type: "Books::Category", category_type: :genre, name: NAMES})
              .group(:item_id).having("COUNT(*) > 1").pluck(:item_id)
          end

          def contradicted
            Categorize::LatestRows.call(kind: KIND).where(enrichable_type: "Books::Book")
              .where("facts->'apply'->'type'->>'reason' = 'type_conflict' AND facts->'apply'->'type'->>'confidence' = 'high'")
              .order(:id).pluck(:enrichable_id, Arel.sql("facts->'apply'->'type'->>'judged'"))
          end
        end
      end
    end
  end
end
