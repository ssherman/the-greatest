# frozen_string_literal: true

module Services
  module Books
    module Categories
      # The categories a book took from a duplicate when the two were merged. Merges
      # copied every one until 2026-12-27, so these are the likeliest to be wrong.
      # A copied link was created at the moment the pair was resolved.
      module MergedLabels
        SAME_MOMENT = 10.seconds

        def self.ids(book)
          moments = ::DuplicateCandidate.merged.where(item_type: "Books::Book")
            .where("item_a_id = :id OR item_b_id = :id", id: book.id).where.not(resolved_at: nil).pluck(:resolved_at)
          return [] if moments.empty?

          ::CategoryItem.direct.where(item: book).pluck(:category_id, :created_at)
            .select { |_, created_at| moments.any? { |moment| (moment - created_at).abs < SAME_MOMENT } }.map(&:first).sort
        end
      end
    end
  end
end
