# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # The review half of WriteLibrary: one review per book, chosen among all
      # the import's rows on it (LibraryRules.review_winner), however many
      # times the book is saved.
      #
      # Only a winner that is a fresh (pending) row changes anything; a book
      # whose winner was saved earlier is already as one save would leave it.
      # What a fresh winner does depends on the review the member has now:
      #
      # - none, and none written earlier by this import: written, as one save
      #   does (a member who deleted the import's review keeps it deleted);
      # - the one this import wrote, with its rating, body and title still as
      #   its row gave them: updated in place for the new winner, or deleted
      #   if the new winner cannot make a valid review (one save would have
      #   written none), with the reason on the winner;
      # - anything else (the member's own review, or the import's edited): left.
      #
      # Reviews are written without callbacks, so the summary is not
      # recalculated per review: the caller recalculates once per book that
      # comes back from #call.
      class WriteReviews
        ERROR_PREFIX = "review not imported"

        # `books` answer to id, saved, fresh and rows (WriteLibrary::BookRows).
        # `applied` is the caller's row id => applied hash, changed in place.
        def self.call(user:, import:, books:, applied:)
          new(user: user, import: import, books: books, applied: applied).call
        end

        def initialize(user:, import:, books:, applied:)
          @user = user
          @import = import
          @books = books
          @applied = applied
          @touched_book_ids = Set.new
        end

        def call
          @reviews = ::Review.where(user: @user, reviewable_type: "Books::Book", reviewable_id: @books.map(&:id)).index_by(&:reviewable_id)
          @books.each { |book| write(book) }
          @touched_book_ids
        end

        private

        def write(book)
          winner = LibraryRules.review_winner(book.rows)
          # A row that was the winner and no longer is has nothing to say.
          book.rows.each { |row| row.error = nil if !row.equal?(winner) && row.error&.start_with?(ERROR_PREFIX) }
          return unless winner&.pending?

          existing = @reviews[book.id]
          if existing.nil?
            write_new(book, winner) if book.saved.none? { |row| review_id(row).present? }
          elsif (holder = book.saved.find { |row| review_id(row) == existing.id }) && untouched?(existing, book, holder)
            replace(book, existing, holder, winner)
          end
        end

        def review_id(row)
          @applied[row.id]["review_id"]
        end

        def write_new(book, winner)
          review = LibraryRules.build_review(@user, book.id, winner)
          unless review.valid?
            winner.error = failure(review)
            return
          end

          attributes = LibraryRules.review_attributes(review, winner, @import.created_at)
          inserted = ::Review.insert_all([attributes], unique_by: :index_reviews_on_user_and_reviewable, returning: %w[id])
          return if inserted.rows.empty?

          @applied[winner.id]["review_id"] = inserted.rows.first.first
          @touched_book_ids << book.id
        end

        # Still what the row that wrote it gave: nothing the member edited.
        def untouched?(review, book, holder)
          given = LibraryRules.build_review(@user, book.id, holder)
          review.rating == given.rating && review.body == ::Services::Reviews::BodySanitizer.call(given.body) && review.title.nil?
        end

        # The review is validated as itself (so the one-review-per-book rule
        # does not fire), then written without callbacks.
        def replace(book, review, holder, winner)
          given = LibraryRules.build_review(@user, book.id, winner)
          review.assign_attributes(rating: given.rating, body: given.body)
          # No saved row keeps an id for the review that is going: a dead id
          # would read as a review the member deleted.
          book.saved.each { |row| @applied[row.id].delete("review_id") }
          @touched_book_ids << book.id
          if review.valid?
            attributes = LibraryRules.review_attributes(review, winner, @import.created_at)
            ::Review.where(id: review.id).update_all(attributes.slice("rating", "body", "created_at", "updated_at"))
            @applied[winner.id]["review_id"] = review.id
          else
            winner.error = failure(review)
            ::Review.where(id: review.id).delete_all
          end
        end

        def failure(review)
          "#{ERROR_PREFIX}: #{review.errors.full_messages.to_sentence}"
        end
      end
    end
  end
end
