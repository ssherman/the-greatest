# frozen_string_literal: true

module Services
  module MatchDecisions
    # Takes an author's older unmatched, still-pending decisions of one finder out
    # of the review queue once a newer decision of that finder exists for the same
    # author. An unmatched decision is a "nothing found" record, so the newer run
    # replaces it. A matched decision is never cleared here, however sure the newer
    # one is: a matched-but-unsure link is a claim a person has to confirm, and only
    # review takes one out. Clearing sets needs_review false and leaves reviewed_at,
    # reviewed_by, reviewed_via, review_note and verdict alone: it is not a review.
    #
    # `call` handles one decision as it is recorded; `stale` is the same rule read
    # in bulk, for the one-time cleanup of rows that piled up before this existed.
    class Supersede
      Result = Struct.new(:success?, :data, :errors, keyword_init: true)

      def self.call(decision:) = new(decision).call

      def self.stale(finders)
        ::MatchDecision.needing_review
          .where(outcome: :unmatched, finder: finders)
          .where.not(subject_id: nil)
          .where(
            "EXISTS (SELECT 1 FROM match_decisions newer " \
            "WHERE newer.finder = match_decisions.finder " \
            "AND newer.subject_type = match_decisions.subject_type " \
            "AND newer.subject_id = match_decisions.subject_id " \
            "AND newer.id > match_decisions.id)"
          )
      end

      def initialize(decision)
        @decision = decision
      end

      def call
        return result(0) if @decision.subject_id.nil?

        count = ::MatchDecision.needing_review
          .where(outcome: :unmatched, finder: @decision.finder,
            subject_type: @decision.subject_type, subject_id: @decision.subject_id)
          .where("id < ?", @decision.id)
          .update_all(needs_review: false, updated_at: Time.current)
        result(count)
      end

      private

      def result(count) = Result.new(success?: true, data: {superseded: count}, errors: [])
    end
  end
end
