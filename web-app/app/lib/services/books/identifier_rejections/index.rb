# frozen_string_literal: true

module Services
  module Books
    module IdentifierRejections
      # Every rejection held in memory, for bulk writers (the legacy sync, the
      # edition backfill) that would otherwise ask Check once per row. The
      # table is small: two queries build it, then every answer is a hash
      # lookup. Matches through Key, so any spelling of the same identity hits.
      class Index
        BOOK = "Books::Book"
        EDITION = "Books::Edition"

        def self.load
          keys = ::Books::IdentifierRejection.pluck(:book_id, :family, :value)
            .map { |book_id, family, value| [book_id, family.to_s, value] }
          book_ids = keys.map(&:first).uniq
          editions = book_ids.empty? ? {} : ::Books::Edition.where(book_id: book_ids).pluck(:id, :book_id).to_h
          new(keys, editions)
        end

        def initialize(keys, edition_book_ids)
          @keys = keys.to_set
          @edition_book_ids = edition_book_ids
        end

        def book_id_for(identifiable_type:, identifiable_id:)
          case identifiable_type.to_s
          when BOOK then identifiable_id
          when EDITION then @edition_book_ids[identifiable_id]
          end
        end

        def rejected?(identifiable_type:, identifiable_id:, identifier_type:, value:)
          return false if @keys.empty?

          book_id = book_id_for(identifiable_type: identifiable_type, identifiable_id: identifiable_id)
          return false unless book_id

          key = Key.call(identifier_type, value)
          !key.nil? && @keys.include?([book_id, *key])
        end
      end
    end
  end
end
