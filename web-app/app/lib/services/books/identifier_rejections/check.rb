# frozen_string_literal: true

module Services
  module Books
    module IdentifierRejections
      # Answers "has an admin permanently rejected this identifier for this
      # book?". Loads the book's rejections once, on first use, and matches
      # through Key so any spelling of the same identity is caught.
      class Check
        # The Check for what an identifier is being attached to: a book, or an
        # edition (which answers for its book). Anything else, or a holder not
        # yet tied to a book, has no rejections to check.
        def self.for(identifiable)
          case identifiable
          when ::Books::Book then identifiable.id && new(identifiable.id)
          when ::Books::Edition then identifiable.book_id && new(identifiable.book_id)
          end
        end

        # Takes a Books::Book or a book id.
        def initialize(book)
          @book_id = book.respond_to?(:id) ? book.id : book
        end

        def rejected?(identifier_type, value)
          !rejection_for(identifier_type, value).nil?
        end

        # [kept_pairs, rejected_pairs] for [type, value] pairs.
        def partition(pairs)
          pairs.partition { |type, value| !rejected?(type, value) }
        end

        def rejection_for(identifier_type, value)
          key = Key.call(identifier_type, value)
          key && rejections[key]
        end

        private

        def rejections
          @rejections ||= ::Books::IdentifierRejection.where(book_id: @book_id)
            .index_by { |rejection| [rejection.family, rejection.value] }
        end
      end
    end
  end
end
