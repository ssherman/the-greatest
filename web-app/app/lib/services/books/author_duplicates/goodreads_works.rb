# frozen_string_literal: true

module Services
  module Books
    module AuthorDuplicates
      # Which books Goodreads treats as one work. A page's best_book_id names the work its edition
      # belongs to; a book holding that id itself belongs to it too. Only works of two books or more
      # are returned.
      module GoodreadsWorks
        module_function

        # {best_book_id => [book_id, ...]}
        def by_work(book_ids)
          return {} if book_ids.empty?

          held = held_ids(book_ids)
          pages = ::Books::GoodreadsPage.where(goodreads_book_id: held.map(&:last).uniq).pluck(:goodreads_book_id, :best_book_id).to_h

          works = Hash.new { |hash, key| hash[key] = Set.new }
          held.each do |book_id, goodreads_id|
            if pages.key?(goodreads_id)
              best = pages[goodreads_id]
              works[best] << book_id if best
            else
              works[goodreads_id] << book_id
            end
          end
          works.select { |_, ids| ids.size > 1 }.transform_values { |ids| ids.to_a.sort }
        end

        # [[book_id, goodreads_id]] for the ids that are whole numbers.
        def held_ids(book_ids)
          ::Identifier.where(identifiable_type: "Books::Book", identifiable_id: book_ids, identifier_type: :books_work_goodreads_id)
            .pluck(:identifiable_id, :value)
            .filter_map { |book_id, value| [book_id, Integer(value.strip, 10)] if value.to_s.strip.match?(/\A\d{1,18}\z/) }
        end
        private_class_method :held_ids
      end
    end
  end
end
