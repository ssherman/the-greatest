# frozen_string_literal: true

module Services
  module Books
    module QueueTypes
      # Books whose first published year, original language, title or subtitle
      # an agent checks against sources, and the one queue type that may
      # overwrite a stored value (RecordAnswer holds the rules). A book is a
      # candidate once, when it came from a request that created it (an admin's,
      # or a reader's that was approved) or when a confident book-facts answer
      # contradicted its year or language. Candidates wait for any open
      # books.book_facts row, so the facts are settled before they are checked.
      class FactCheck < Services::EnrichmentQueue::Type
        extend BookScope

        VERSION = 1

        class << self
          def kind = Services::Books::FactCheck::RecordAnswer::KIND

          def label = "Fact check"

          def version = VERSION

          def target_class = ::Books::Book

          def candidates(scope:)
            base_relation(scope: scope).where(not_checked_sql).where(no_open_book_facts_sql).where(reason_sql)
          end

          # A public book stays needed after it was checked, so Re-queue reaches an
          # agent; "checked once" is the fill's rule, not the claim's.
          def still_needed?(book)
            ::Books::Book.where(id: book.id, provisional: false).exists?
          end

          def payload(book) = Services::Books::FactCheck::Payload.call(book)

          def reference = {"answer_schema" => answer_schema}

          def prompt_locals
            {fact_rules: Services::Ai::Tasks::Books::BookFactsTask::FACT_RULES}
          end

          def answer_schema
            Services::Books::FactCheck::AnswerSchema.to_json_schema.deep_stringify_keys
          end

          def admin_changes? = true

          def apply(request)
            row = Services::Books::FactCheck::RecordAnswer.call(
              book: request.enrichable, answer: request.answer.deep_symbolize_keys,
              citations: request.sources.uniq,
              extra_facts: LedgerEntries.for_request(request, context: "agent")
            )
            Services::EnrichmentQueue::Type::Result.new(success?: true, data: {enrichment: row, outcome: row.outcome}, errors: [])
          end

          private

          def not_checked_sql
            ActiveRecord::Base.sanitize_sql_array([
              "NOT EXISTS (SELECT 1 FROM enrichments fc WHERE fc.enrichable_type = 'Books::Book' " \
              "AND fc.enrichable_id = books_books.id AND fc.kind = ? AND fc.outcome <> ?)",
              kind, ::Enrichment.outcomes.fetch("failed")
            ])
          end

          def no_open_book_facts_sql
            ActiveRecord::Base.sanitize_sql_array([
              "NOT EXISTS (SELECT 1 FROM enrichment_requests r WHERE r.enrichable_type = 'Books::Book' " \
              "AND r.enrichable_id = books_books.id AND r.kind = 'books.book_facts' AND r.status IN (?))",
              %w[pending claimed submitted].map { ::EnrichmentRequest.statuses.fetch(it) }
            ])
          end

          # The submission clause is the predicate of Payload.submission_for, so a
          # queued book's payload reason agrees with why it was queued.
          def reason_sql
            binds = {
              admin: ::Books::BookSubmission.origins.fetch("admin"),
              approved: ::Books::BookSubmission.review_statuses.fetch("approved"),
              failed: ::Enrichment.outcomes.fetch("failed"),
              skipped: ::Enrichment.outcomes.fetch("skipped")
            }
            sql = <<~SQL.squish
              (EXISTS (SELECT 1 FROM books_book_submissions s WHERE s.book_id = books_books.id AND s.created_book
                 AND (s.origin = :admin OR s.review_status = :approved))
              OR EXISTS (
                SELECT 1 FROM (
                  SELECT e.facts FROM enrichments e WHERE e.enrichable_type = 'Books::Book' AND e.enrichable_id = books_books.id
                    AND e.kind = 'books.book_facts' AND e.outcome NOT IN (:failed, :skipped)
                  ORDER BY e.id DESC LIMIT 1
                ) latest
                WHERE (latest.facts->'first_published_year'->>'reason' = 'already_set'
                       AND latest.facts->'first_published_year'->>'confidence' = 'high'
                       AND jsonb_typeof(latest.facts->'first_published_year'->'value') = 'number'
                       AND (latest.facts->'first_published_year'->>'value')::numeric IS DISTINCT FROM books_books.first_published_year)
                   OR (latest.facts->'original_language'->>'reason' = 'already_set'
                       AND latest.facts->'original_language'->>'confidence' = 'high'
                       AND NOT EXISTS (SELECT 1 FROM languages l WHERE l.id = books_books.original_language_id
                                       AND lower(l.name) = lower(btrim(latest.facts->'original_language'->>'value'))))
              ))
            SQL
            ActiveRecord::Base.sanitize_sql_array([sql, binds])
          end
        end
      end
    end
  end
end
