# frozen_string_literal: true

module Services
  module Books
    module Covers
      # The enrichment ledger row for a cover attempt by the sweep, the agent
      # queue or the admin tool. Callers decide which attempts are worth a row.
      module Ledger
        KIND = "books.cover"

        module_function

        def record(book:, mode:, provider:, outcome:, reason: nil, facts: {}, citations: [], error: nil)
          book.enrichments.create!(kind: KIND, mode: mode, provider: provider, outcome: outcome,
            reason: reason&.to_s, facts: facts, citations: citations, error: error)
        end
      end
    end
  end
end
