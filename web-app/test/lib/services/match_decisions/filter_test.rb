require "test_helper"

module Services
  module MatchDecisions
    class FilterTest < ActiveSupport::TestCase
      setup do
        @scope = MatchDecision.where(finder: DataImporters::FinderRegistry.for_domain(:books).map(&:finder))
      end

      def ids(params) = Filter.call(@scope, params).pluck(:id)

      test "defaults to pending with verify runs hidden" do
        result = ids({})

        assert_includes result, match_decisions(:low_confidence_book_match).id
        assert_not_includes result, match_decisions(:war_and_peace_sweep).id
        assert_not_includes result, match_decisions(:reviewed_book_match).id
      end

      test "reviewed and verify values select reviewed rows and include verify runs" do
        assert_equal [match_decisions(:reviewed_book_match).id], ids({reviewed: "reviewed"})
        assert_includes ids({reviewed: "all", verify: "include"}), match_decisions(:war_and_peace_sweep).id
      end

      test "a decision waiting for a person leaves the pending view and has its own" do
        waiting = match_decisions(:low_confidence_book_match)
        waiting.update!(needs_human_at: Time.current, needs_human_reason: "Cannot tell")

        assert_not_includes ids({}), waiting.id
        assert_equal [waiting.id], ids({reviewed: "needs_human"})
        assert_includes ids({reviewed: "all"}), waiting.id
        assert_not_includes ids({reviewed: "reviewed"}), waiting.id
      end

      test "an entity of another domain matches nothing and an unknown one is ignored" do
        assert_empty ids({entity: "album"})
        assert_equal ids({}), ids({entity: "cheese"})
      end

      test "subject_id narrows to one subject's decisions, combined with entity, and blank changes nothing" do
        wikidata = "Services::Books::Authors::ResolveWikidata"
        viaf = "Services::Books::Authors::ResolveViaf"
        tolstoy = books_authors(:tolstoy)
        king = books_authors(:king)
        make = ->(finder, author) {
          MatchDecision.create!(finder: finder, subject: author, outcome: :matched, confidence: :low, decided_by: :ai, needs_review: true)
        }
        mine = make.call(wikidata, tolstoy)
        mine_viaf = make.call(viaf, tolstoy)
        other = make.call(wikidata, king)

        found = ids({subject_id: tolstoy.id.to_s, reviewed: "all"})
        assert_includes found, mine.id
        assert_includes found, mine_viaf.id
        assert_not_includes found, other.id
        assert_equal [mine.id], ids({subject_id: tolstoy.id, entity: "wikidata-link", reviewed: "all"})
        assert_includes ids({subject_id: ""}), other.id
        assert_equal ids({}), ids({subject_id: nil})
      end

      test "outcome, confidence and decided_by narrow the scope and unknown values are ignored" do
        assert_equal [match_decisions(:new_book_created).id], ids({outcome: "unmatched", confidence: "low"})
        assert_equal ids({}), ids({outcome: "maybe", confidence: "huge", decided_by: "magic"})
      end
    end
  end
end
