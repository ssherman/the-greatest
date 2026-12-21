# frozen_string_literal: true

module Services
  module Books
    module AuthorDuplicates
      # The books the importer's author list check matched to a book we hold (Books::Book::Finder#second_look),
      # newest first, for a person to read. A wrong match shares no title words with the book, is recorded at
      # high confidence so no agent sees it, and is reused for every later import of the same Goodreads edition,
      # so this listing is the only way to see them. Read only: it changes nothing.
      #
      # Each row: decision_id, created_at, confidence, incoming_title, incoming_authors, incoming_year, book_id,
      # book_title (or "gone" when the record no longer exists), book_authors (the first three), book_year,
      # subject ("Type#id", or nil) and reason.
      module ImportMatches
        AUTHORS_SHOWN = 3

        module_function

        def call(since: 7.days.ago, limit: 200)
          decisions = scope(since).limit(limit).to_a
          books = ::Books::Book.where(id: decisions.map(&:record_id)).includes(:authors).index_by(&:id)
          decisions.map { |decision| row(decision, books[decision.record_id]) }
        end

        def count(since: nil)
          scope(since).count
        end

        def scope(since)
          matches = ::MatchDecision.for_finder(::DataImporters::Books::Book::Finder).where(outcome: :matched)
            .where("reason LIKE ?", "#{::MatchDecision.sanitize_sql_like(::DataImporters::Books::Book::Finder::AUTHOR_LIST_REASON)}%")
          matches = matches.where(created_at: since..) if since
          matches.order(created_at: :desc, id: :desc)
        end
        private_class_method :scope

        def row(decision, book)
          query = decision.query || {}
          {
            decision_id: decision.id, created_at: decision.created_at, confidence: decision.confidence,
            incoming_title: query["title"], incoming_authors: Array(query["author_names"]), incoming_year: query["year"],
            book_id: decision.record_id, book_title: book ? book.title : "gone",
            book_authors: book ? book.authors.first(AUTHORS_SHOWN).map(&:name) : [],
            book_year: book&.first_published_year,
            subject: decision.subject_type && "#{decision.subject_type}##{decision.subject_id}",
            reason: decision.reason
          }
        end
        private_class_method :row
      end
    end
  end
end
