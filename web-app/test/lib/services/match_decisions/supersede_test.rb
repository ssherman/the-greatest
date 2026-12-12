require "test_helper"

module Services
  module MatchDecisions
    class SupersedeTest < ActiveSupport::TestCase
      WIKIDATA = "Services::Books::Authors::ResolveWikidata"
      VIAF = "Services::Books::Authors::ResolveViaf"

      setup do
        @tolstoy = books_authors(:tolstoy)
        @king = books_authors(:king)
      end

      def decide(author, finder: WIKIDATA, outcome: :unmatched, decided_by: :ai, confidence: :low, needs_review: true, reviewed_at: nil)
        MatchDecision.create!(finder: finder, subject: author, outcome: outcome, decided_by: decided_by,
          confidence: confidence, needs_review: needs_review, reviewed_at: reviewed_at,
          verify: false, query: {}, candidates: [])
      end

      test "a new decision unflags the author's older pending unmatched decisions of the same finder" do
        old_ai = decide(@tolstoy)
        old_fallback = decide(@tolstoy, decided_by: :fallback)
        newest = decide(@tolstoy, outcome: :matched, confidence: :certain, decided_by: :identifier, needs_review: false)

        assert_equal 2, Supersede.call(decision: newest).data[:superseded]
        assert_equal [false, false], [old_ai.reload.needs_review, old_fallback.reload.needs_review]
        assert_nil old_ai.reviewed_at
      end

      test "never touches a matched decision, a reviewed one, another finder's, or another author's" do
        matched = decide(@tolstoy, outcome: :matched, confidence: :medium)
        reviewed = decide(@tolstoy, reviewed_at: 1.day.ago)
        viaf = decide(@tolstoy, finder: VIAF)
        other_author = decide(@king)
        newest = decide(@tolstoy, outcome: :matched, confidence: :certain, decided_by: :identifier, needs_review: false)

        Supersede.call(decision: newest)

        assert_equal [true, true, true, true], [matched, reviewed, viaf, other_author].map { |d| d.reload.needs_review }
      end

      test "superseding from an older decision leaves the newer ones alone" do
        first = decide(@tolstoy)
        second = decide(@tolstoy)
        Supersede.call(decision: first)
        assert second.reload.needs_review
      end

      test "a decision with no subject supersedes nothing" do
        assert_equal 0, Supersede.call(decision: MatchDecision.new(finder: WIKIDATA)).data[:superseded]
      end

      test "stale lists exactly the pending unmatched decisions a newer one of the same finder and author replaced" do
        decide(@tolstoy, finder: VIAF)
        decide(@king)
        decide(music_albums(:dark_side_of_the_moon)).update_columns(subject_id: @tolstoy.id)
        decide(@tolstoy, reviewed_at: 1.day.ago)
        stale = decide(@tolstoy, decided_by: :fallback)
        decide(@tolstoy, outcome: :matched, confidence: :medium)
        decide(@tolstoy, decided_by: :fallback)

        assert_equal [stale.id], Supersede.stale([WIKIDATA, VIAF]).pluck(:id)
      end
    end
  end
end
