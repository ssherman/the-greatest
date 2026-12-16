# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # Deletes the provisional books and authors an import created that
      # nothing else uses (ProvisionalReferences): what a rejection removes
      # after the member's list items and reviews are gone. A record that was
      # approved (no longer provisional) stays. Revert calls it, and so does
      # the recovery sweep for a day after a rejection, because a lookup or a
      # run that was creating a book while the import was being rejected can
      # commit it after Revert has looked: its records name the import, so
      # the next call finds and removes it.
      #
      # Not a transaction of its own: Revert's is the one it runs in, and the
      # sweep deletes one record at a time, which is safe to repeat.
      class DeleteCreated
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        def self.call(import:)
          new(import: import).call
        end

        def initialize(import:)
          @import = import
        end

        def call
          Result.new(success?: true, data: {book_ids: delete_books, author_ids: delete_authors}, errors: [])
        end

        private

        def delete_books
          ids = @import.records.created.where(record_type: "Books::Book").select(:record_id)
          ::Books::Book.where(id: ids, provisional: true).to_a.filter_map do |book|
            next if ProvisionalReferences.book_used_elsewhere?(book, import: @import)

            book.destroy!
            book.id
          end
        end

        def delete_authors
          ids = @import.records.created.where(record_type: "Books::Author").select(:record_id)
          ::Books::Author.where(id: ids, provisional: true).to_a.filter_map do |author|
            next if ProvisionalReferences.author_used?(author)

            author.destroy!
            author.id
          end
        end
      end
    end
  end
end
