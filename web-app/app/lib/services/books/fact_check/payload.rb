# frozen_string_literal: true

module Services
  module Books
    module FactCheck
      # What an agent is handed for one book it fact-checks: the dossier's view,
      # each checked field with its stored value, author and protection, what our
      # earlier steps claimed about the year and language, and (for a book an
      # admin request just created) the request itself. All plain JSON values.
      class Payload
        EVIDENCE_KEYS = %w[wikidata wikipedia worldcat goodreads].freeze
        CLAIM_KEYS = %w[first_published_year original_language].freeze
        CLAIM_KINDS = %w[books.goodreads books.book_facts books.fact_check].freeze
        MAX_CLAIMS = 10

        def self.call(book) = new(book).call

        # The newest request that created this book and was an admin's, or a
        # reader's that was approved. A request that merely matched the book, or
        # a reader's that was rejected, says nothing about how it came to exist.
        def self.submission_for(book)
          book.submissions.where(created_book: true)
            .merge(::Books::BookSubmission.origin_admin.or(::Books::BookSubmission.review_approved))
            .order(created_at: :desc, id: :desc).first
        end

        def initialize(book)
          @book = book
        end

        def call
          dossier = Services::Books::Categorize::Dossier.build(book: @book)
          submission = self.class.submission_for(@book)
          {
            "book_id" => @book.id,
            "reason" => submission ? "new_book" : "conflict",
            "record" => dossier.record,
            "fields" => fields,
            "claims" => claims,
            "evidence" => dossier.to_ledger.slice(*EVIDENCE_KEYS),
            "submission" => submission && submission_hash(submission)
          }
        end

        private

        def fields
          protected_columns = Protection.for(@book)
          FIELDS.each_with_object({}) do |(key, column), hash|
            value = (key == "original_language") ? @book.original_language&.name : @book.public_send(column)
            hash[key] = {"value" => value, "written_by" => written_by(key), "protected" => protected_columns.include?(column)}
          end
        end

        def written_by(key)
          row = Enrichment.where(enrichable: @book).where("facts -> ? ->> 'applied' = 'true'", key)
            .order(created_at: :desc, id: :desc).first
          row ? "#{row.kind} #{row.mode}" : "unknown"
        end

        def claims
          CLAIM_KEYS.index_with do |key|
            rows = Enrichment.where(enrichable: @book, kind: CLAIM_KINDS)
              .where("facts -> ? ->> 'value' IS NOT NULL", key)
              .order(created_at: :desc, id: :desc).limit(MAX_CLAIMS).to_a.reverse
            rows.map do |row|
              fact = row.facts[key]
              {"step" => row.kind, "mode" => row.mode, "value" => fact["value"], "confidence" => fact["confidence"],
               "applied" => fact["applied"], "on" => row.created_at.to_date.iso8601}
            end
          end
        end

        def submission_hash(row)
          {
            "method" => row.input_method, "typed_title" => row.typed_title, "typed_author_names" => row.typed_author_names,
            "raw_input" => row.raw_input, "list_id" => row.list_id, "list_position" => row.list_position,
            "candidates" => candidates(row)
          }
        end

        # The finder's snapshot of what it considered, as the admin submission
        # resource reads it (match_decision.candidates), trimmed. The snapshot's
        # own evidence is enough here; the resource's live per-record summaries
        # cost a finder call. An Open Library work no local book holds has no
        # record, so its source and key are the external ones; one a local book
        # also holds keeps its Open Library words under external_*. "chosen"
        # marks the candidate the book came from: the one the finder accepted,
        # or the one at selected_index (counted from one).
        def candidates(row)
          decision = row.match_decision
          Array(decision&.candidates).each_with_index.map do |candidate, index|
            evidence = candidate["evidence"] || {}
            {"source" => candidate["external_source"] || "local",
             "key" => candidate["external_key"] || "#{candidate["record_type"]}:#{candidate["record_id"]}",
             "title" => evidence["title"] || evidence["external_title"],
             "year" => evidence["year"] || evidence["external_year"],
             "creators" => evidence["creators"] || evidence["external_creators"],
             "chosen" => evidence["external_verdict"] == "accept" || decision.selected_index == index + 1}
          end
        end
      end
    end
  end
end
