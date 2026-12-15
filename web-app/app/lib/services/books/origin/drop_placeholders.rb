# frozen_string_literal: true

module Services
  module Books
    module Origin
      # A book keeps one origin. When it has a real country next to Unknown or Multiple, the
      # real country is the answer and the placeholder rows are noise left by legacy data, so
      # they go without anyone judging the book. Books whose only origins are placeholders, and
      # books with two real countries, are left for a person or the Codex batch.
      #
      # Dry run by default. Rows go through destroy! so book_count stays right; each changed
      # book is reindexed once, in the same transaction as its rows. Idempotent.
      class DropPlaceholders
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        def self.call(apply: false)
          new(apply: apply).call
        end

        def initialize(apply:)
          @apply = apply
        end

        def call
          placeholder_ids = ::Books::Country.where(slug: ::Books::Country::PLACEHOLDER_SLUGS).pluck(:id)
          rows = ::Books::BookCountry
            .where(country_id: placeholder_ids)
            .where(book_id: ::Books::BookCountry.where.not(country_id: placeholder_ids).select(:book_id))
          book_ids = rows.distinct.order(:book_id).pluck(:book_id)
          removed = rows.count

          book_ids.each { |book_id| drop(book_id, placeholder_ids) } if @apply

          Result.new(success?: true, data: {book_ids: book_ids, links_removed: removed}, errors: [])
        end

        private

        def drop(book_id, placeholder_ids)
          ActiveRecord::Base.transaction do
            book = ::Books::Book.lock.find(book_id)
            book.book_countries.where(country_id: placeholder_ids).find_each(&:destroy!)
            SearchIndexRequest.create!(parent: book, action: :index_item)
          end
        end
      end
    end
  end
end
