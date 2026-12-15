# frozen_string_literal: true

require "test_helper"

module Services
  module MatchDecisions
    class UnflagConfidentCreatesTest < ActiveSupport::TestCase
      include BookSubmissionHelper
      include GoodreadsImportHelper

      BOOK_FINDER = "DataImporters::Books::Book::Finder"

      def decide(subject, finder: BOOK_FINDER, outcome: :unmatched, decided_by: :ai, confidence: :high, reviewed_at: nil)
        MatchDecision.create!(finder: finder, subject: subject, outcome: outcome, decided_by: decided_by,
          confidence: confidence, needs_review: true, reviewed_at: reviewed_at,
          verify: false, query: {}, candidates: [])
      end

      test "dry run counts confident creates by subject and changes nothing" do
        a = decide(book_submission)
        b = decide(goodreads_edition)
        data = UnflagConfidentCreates.call.data
        assert_equal [2, {"Books::BookSubmission" => 1, "Books::GoodreadsEdition" => 1}, false],
          [data[:total], data[:by_subject], data[:applied]]
        assert_equal [true, true], [a.reload.needs_review, b.reload.needs_review]
      end

      test "apply unflags them and never marks them reviewed" do
        decisions = [decide(book_submission), decide(goodreads_edition)]
        data = UnflagConfidentCreates.call(apply: true).data
        assert data[:applied]
        decisions.each do |d|
          d.reload
          assert_equal [false, nil, nil, nil], [d.needs_review, d.reviewed_at, d.reviewed_by_id, d.verdict]
        end
      end

      test "a decision that is no longer flagged is not counted" do
        decide(book_submission).update_column(:needs_review, false)
        data = UnflagConfidentCreates.call.data
        assert_equal [0, {}], [data[:total], data[:by_subject]]
      end

      test "leaves every other flagged decision alone" do
        submission = book_submission
        others = [
          decide(submission, outcome: :matched, confidence: :medium),
          decide(submission, confidence: :medium),
          decide(submission, confidence: :low),
          decide(submission, decided_by: :fallback, confidence: :low),
          decide(submission, outcome: :matched),
          decide(submission, decided_by: :rule),
          decide(submission, reviewed_at: 1.day.ago),
          decide(books_authors(:king), finder: "DataImporters::Books::Author::Finder")
        ]
        result = UnflagConfidentCreates.call(apply: true)
        assert_equal 0, result.data[:total]
        assert_equal [true] * 8, others.map { |d| d.reload.needs_review }
      end
    end
  end
end
