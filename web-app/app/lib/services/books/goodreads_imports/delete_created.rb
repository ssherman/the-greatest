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
      # Safe to repeat: the sweep calls it again for a day after a rejection.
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

        # Each record is read again under its own row lock, still provisional,
        # and only then checked and destroyed: what was read a moment ago may
        # since have been published (PromoteRecords, a book submission), been
        # matched by another reader's edition, or been credited on another
        # book, and the lock holds those changes off (their foreign-key checks
        # wait) until the record is gone or kept. Ids in order, one short
        # savepoint each; inside Revert the locks last until it commits.
        def delete_books
          created_ids("Books::Book", ::Books::Book).filter_map do |id|
            ActiveRecord::Base.transaction(requires_new: true) do
              book = ::Books::Book.where(provisional: true).lock.find_by(id: id)
              next if book.nil? || ProvisionalReferences.book_used_elsewhere?(book, import: @import)

              book.destroy!
              id
            end
          end
        end

        def delete_authors
          created_ids("Books::Author", ::Books::Author).filter_map do |id|
            ActiveRecord::Base.transaction(requires_new: true) do
              author = ::Books::Author.where(provisional: true).lock.find_by(id: id)
              next if author.nil? || ProvisionalReferences.author_used?(author)

              author.destroy!
              id
            end
          end
        end

        def created_ids(record_type, model)
          model.where(id: @import.records.created.where(record_type: record_type).select(:record_id), provisional: true).order(:id).pluck(:id)
        end
      end
    end
  end
end
