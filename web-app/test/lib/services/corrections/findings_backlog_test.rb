# frozen_string_literal: true

require "test_helper"

module Services
  module Corrections
    class FindingsBacklogTest < ActiveSupport::TestCase
      setup do
        @book = books_books(:war_and_peace)
        @other = books_books(:crime_and_punishment)
        @author = books_authors(:tolstoy)
      end

      def lines = FindingsBacklog.each_line.to_a

      def line_for(source, id) = lines.find { |l| l[:source] == source && l[:id] == id }

      test "yields matching notes from each source" do
        request = EnrichmentRequest.create!(enrichable: @book, kind: "books.origin", reason: "missing",
          note: "The wrong author is linked to this edition.")
        correction = ::Correction.create!(correctable: @book, notes: "x", resolution_notes: "Left unchanged; worth reviewing separately.")
        a, b = [@book.id, @other.id].sort
        candidate = DuplicateCandidate.create!(item_type: "Books::Book", item_a_id: a, item_b_id: b, source: :human,
          resolution_note: "Two records for one book, not merged.", needs_human_reason: "Misspelled author name")
        decision = MatchDecision.create!(finder: "X", outcome: :matched, confidence: :low, decided_by: :ai,
          subject: @author, needs_human_reason: "Typo in the author name")

        assert_equal [@book.id, nil, "The wrong author is linked to this edition."],
          line_for("enrichment_requests.note", request.id).values_at(:book_id, :author_id, :note)
        assert_equal @book.id, line_for("corrections.resolution_notes", correction.id)[:book_id]
        assert_equal @book.id, line_for("duplicate_candidates.resolution_note", candidate.id)[:book_id]
        assert_equal @book.id, line_for("duplicate_candidates.needs_human_reason", candidate.id)[:book_id]
        author_line = line_for("match_decisions.needs_human_reason", decision.id)
        assert_equal @author.id, author_line[:author_id]
        assert_includes @author.books.pluck(:id), author_line[:book_id]
        assert_match(/\A\d{4}-\d\d-\d\dT/, author_line[:at])
      end

      test "exports notes that say a record is wrong or belongs to a different person" do
        dates = EnrichmentRequest.create!(enrichable: @book, kind: "books.categories", reason: "missing",
          note: "The linked author dates belong to a different person.")
        credit = EnrichmentRequest.create!(enrichable: @book, kind: "books.cover", reason: "missing",
          note: "The catalog credits the wrong translator for this edition.")
        mis = EnrichmentRequest.create!(enrichable: @book, kind: "books.evidence", reason: "missing",
          note: "Misattributed to the essayist; an erroneous link.")

        [dates, credit, mis].each do |request|
          assert line_for("enrichment_requests.note", request.id), request.note
        end
      end

      test "skips rows whose book is gone" do
        gone = EnrichmentRequest.create!(enrichable: @book, kind: "books.origin", reason: "missing", note: "Wrong year on this book")
        EnrichmentRequest.where(id: gone.id).update_all(enrichable_id: 0)
        no_books = ::Books::Author.create!(name: "Nobody Yet")
        authorless = MatchDecision.create!(finder: "X", outcome: :matched, confidence: :low, decided_by: :ai,
          subject: no_books, needs_human_reason: "Wrong person linked")

        assert_nil line_for("enrichment_requests.note", gone.id)
        assert_nil line_for("match_decisions.needs_human_reason", authorless.id)
      end

      test "ignores notes without a finding" do
        quiet = EnrichmentRequest.create!(enrichable: @book, kind: "books.origin", reason: "missing", note: "Set the origin to France.")

        assert_nil line_for("enrichment_requests.note", quiet.id)
      end

      test "does not export the merge rationale of a merged duplicate" do
        a, b = [@book.id, @other.id].sort
        merged = DuplicateCandidate.create!(item_type: "Books::Book", item_a_id: a, item_b_id: b, source: :human,
          status: :merged, resolution_note: "Wrong author listed on one record; same book, merged.")

        assert_nil line_for("duplicate_candidates.resolution_note", merged.id)
      end

      test "exports conflict and namesake notes" do
        conflict = EnrichmentRequest.create!(enrichable: @book, kind: "books.origin", reason: "missing", note: "The year conflicts with the identified work.")
        namesake = EnrichmentRequest.create!(enrichable: @author, kind: "books.author", reason: "missing", note: "Appears to be a namesake.")

        assert line_for("enrichment_requests.note", conflict.id)
        assert line_for("enrichment_requests.note", namesake.id)
      end

      test "writes nothing" do
        EnrichmentRequest.create!(enrichable: @book, kind: "books.origin", reason: "missing", note: "Wrong year")

        assert_no_difference -> { [EnrichmentRequest.count, ::Correction.count, MatchDecision.count].sum } do
          lines
        end
      end
    end
  end
end
