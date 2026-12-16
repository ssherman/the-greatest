# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # An admin's approval of a finished member import (Goodreads import spec
      # §10, R5):
      #
      # 1. Unticked records are deleted, when still provisional and nothing
      #    else uses them (DeleteProvisional); a record something else uses is
      #    kept and reported.
      # 2. Every provisional book the import created or its editions link to
      #    is promoted, with its provisional authors, and so is every
      #    provisional author it created (PromoteRecords). An unticked author
      #    still credited on a promoted book is promoted with it.
      # 3. Enrichment is queued (PromoteRecords).
      #
      # A provisional book several imports reference is promoted by whichever
      # is approved first.
      #
      # confirmed_only: the run's own approval, with nobody looking. An export
      # is a text file that can name anything, so only Goodreads' page for a
      # book (an edition verified against it) shows that the book exists. Books
      # without one stay provisional with their authors, and the import stays
      # pending while it has any, for an admin to approve or reject.
      class Approve
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        def self.call(import:, reviewer:, exclude_book_ids: [], exclude_author_ids: [], confirmed_only: false)
          new(import: import, reviewer: reviewer, exclude_book_ids: exclude_book_ids, exclude_author_ids: exclude_author_ids,
            confirmed_only: confirmed_only).call
        end

        def initialize(import:, reviewer:, exclude_book_ids:, exclude_author_ids:, confirmed_only:)
          @import = import
          @reviewer = reviewer
          @exclude_book_ids = Array(exclude_book_ids).map(&:to_i).to_set
          @exclude_author_ids = Array(exclude_author_ids).map(&:to_i).to_set
          @confirmed_only = confirmed_only
        end

        def call
          refusal = nil
          kept = []
          deleted = []
          promoted = nil
          unconfirmed = []
          ActiveRecord::Base.transaction do
            # Checked under the lock, on the reloaded row: a reject that
            # committed first wins over this approval.
            @import.lock!
            refusal = refusal_reason
            next if refusal

            excluded_records.each do |record|
              result = DeleteProvisional.call(import: @import, record: record)
              result.data[:deleted] ? deleted << [record.id, record.class.name] : kept << [record.id, result.errors.first]
            end
            books = promotable_books
            books, unconfirmed = split_confirmed(books) if @confirmed_only
            authors = promotable_authors(books)
            authors.each { |author| kept << [author.id, "Kept: still credited on a promoted book."] if @exclude_author_ids.include?(author.id) && credited_on?(author, books) }
            promoted = PromoteRecords.call(books: books, authors: authors.reject { |author| @exclude_author_ids.include?(author.id) && !credited_on?(author, books) })
            @import.update!(review_status: :approved, reviewed_by: @reviewer, reviewed_at: Time.current) if unconfirmed.empty?
          end
          return Result.new(success?: false, data: {}, errors: [refusal]) if refusal

          data = {
            promoted_book_ids: promoted.data[:book_ids],
            promoted_author_ids: promoted.data[:author_ids],
            unconfirmed_book_ids: unconfirmed.map(&:id),
            deleted: deleted,
            kept: kept.uniq
          }
          Result.new(success?: true, data: data, errors: [])
        end

        private

        def refusal_reason
          return "Only member imports are approved here." unless @import.member?
          return "Only a finished import can be approved." unless @import.complete?
          "This import is already #{@import.review_status}." unless @import.review_pending?
        end

        # Only records this import created can be unticked: an approval is
        # not a way to delete any provisional record by id.
        def excluded_records
          created = @import.records.created
          ::Books::Book.where(id: @exclude_book_ids.to_a).where(id: created.where(record_type: "Books::Book").select(:record_id)).to_a +
            ::Books::Author.where(id: @exclude_author_ids.to_a).where(id: created.where(record_type: "Books::Author").select(:record_id)).to_a
        end

        def promotable_books
          ids = @import.records.created.where(record_type: "Books::Book").select(:record_id)
          ::Books::Book.where(provisional: true).where(id: ids)
            .or(::Books::Book.where(provisional: true).where(id: @import.editions.select(:book_id)))
            .where.not(id: @exclude_book_ids.to_a).includes(:authors, :book_authors).to_a
        end

        def split_confirmed(books)
          confirmed_ids = ::Books::GoodreadsEdition.verification_verified.where(book_id: books.map(&:id)).pluck(:book_id).to_set
          books.partition { |book| confirmed_ids.include?(book.id) }
        end

        def promotable_authors(books)
          return books.flat_map(&:authors).select(&:provisional?).uniq if @confirmed_only

          ids = @import.records.created.where(record_type: "Books::Author").select(:record_id)
          (::Books::Author.where(provisional: true, id: ids).to_a + books.flat_map(&:authors).select(&:provisional?)).uniq
        end

        def credited_on?(author, books)
          books.any? { |book| book.book_authors.any? { |book_author| book_author.author_id == author.id } }
        end
      end
    end
  end
end
