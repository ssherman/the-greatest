# frozen_string_literal: true

module Services
  module MatchDecisions
    # One-time cleanup for decisions recorded under the old flag rule, which
    # flagged every AI book create. A high-confidence create needs no person, so
    # this unflags those still pending. Unflagging is not a review: reviewed_at,
    # reviewer and verdict stay untouched. Safe to repeat.
    class UnflagConfidentCreates
      Result = Struct.new(:success?, :data, :errors, keyword_init: true)

      FINDER = "DataImporters::Books::Book::Finder"

      def self.call(apply: false) = new(apply: apply).call

      def initialize(apply:)
        @apply = apply
      end

      def call
        scope = ::MatchDecision.needing_review
          .where(finder: FINDER, outcome: :unmatched, decided_by: :ai, confidence: :high)
        by_subject = scope.group(:subject_type).count.transform_keys(&:to_s)
        total = by_subject.values.sum
        scope.update_all(needs_review: false, updated_at: Time.current) if @apply
        Result.new(success?: true, errors: [], data: {total: total, by_subject: by_subject, applied: @apply})
      end
    end
  end
end
