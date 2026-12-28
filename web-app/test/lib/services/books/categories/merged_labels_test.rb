require "test_helper"

module Services
  module Books
    module Categories
      class MergedLabelsTest < ActiveSupport::TestCase
        test "only direct links made at the moment one of the book's own pairs was merged" do
          book, duplicate, other = %w[Survivor Duplicate Other].map { ::Books::Book.create!(title: it) }
          merged_at = Time.zone.local(2026, 12, 18, 3, 12, 30)
          pair(book, duplicate, :merged, merged_at)
          pair(book, other, :not_duplicate, merged_at + 1.day)

          before = link(book, merged_at - 9.seconds)
          after = link(book, merged_at + 9.seconds)
          link(book, merged_at + 10.seconds)
          link(book, merged_at + 1.day)
          link(book, merged_at, source: :inherited)
          link(other, merged_at)

          assert_equal [before, after].sort, MergedLabels.ids(book)
          assert_empty MergedLabels.ids(other)
        end

        private

        def pair(one, two, status, resolved_at)
          a, b = [one.id, two.id].minmax
          ::DuplicateCandidate.create!(item_type: "Books::Book", item_a_id: a, item_b_id: b, source: :bulk_verify, status: status, resolved_at: resolved_at)
        end

        def link(book, created_at, source: :legacy)
          category = ::Books::Category.create!(name: "Label #{SecureRandom.hex(4)}", category_type: :subject)
          CategoryItem.create!(item: book, category: category, source: source, created_at: created_at)
          category.id
        end
      end
    end
  end
end
