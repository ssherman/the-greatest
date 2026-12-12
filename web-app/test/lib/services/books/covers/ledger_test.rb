require "test_helper"

module Services
  module Books
    module Covers
      class LedgerTest < ActiveSupport::TestCase
        test "writes a books.cover row on the book" do
          book = books_books(:war_and_peace)

          row = Ledger.record(book: book, mode: :sourced, provider: "sweep", outcome: :applied,
            reason: :upgraded, facts: {"width" => 300})

          assert_equal ["books.cover", "sourced", "sweep", "applied", "upgraded", {"width" => 300}],
            [row.kind, row.mode, row.provider, row.outcome, row.reason, row.facts]
          assert_equal book, row.enrichable
        end
      end
    end
  end
end
