require "test_helper"

module Services
  module Books
    module Authors
      class ClearDecisionQueueTest < ActiveSupport::TestCase
        WIKIDATA = "Services::Books::Authors::ResolveWikidata"
        VIAF = "Services::Books::Authors::ResolveViaf"

        setup do
          stub_workflow_dispatch
          # tolstoy has a running author run in the fixtures; these two do not.
          @king = books_authors(:king)
          @bachman = books_authors(:bachman)
        end

        def decide(author, finder: WIKIDATA, outcome: :unmatched, decided_by: :ai, confidence: :low, needs_review: true, reviewed_at: nil)
          MatchDecision.create!(finder: finder, subject: author, outcome: outcome, decided_by: decided_by,
            confidence: confidence, needs_review: needs_review, reviewed_at: reviewed_at,
            verify: false, query: {}, candidates: [])
        end

        def clear_runs = WorkflowRun.where(initiated_by: ClearDecisionQueue::INITIATED_BY)

        test "a dry run counts and changes nothing" do
          decide(@king) # unmatched AI
          decide(@bachman, decided_by: :fallback)
          data = ClearDecisionQueue.call.data
          assert_equal [1, 0, 1, 0, 0], data.values_at(:no_match, :superseded, :rerun_wikidata, :rerun_viaf, :already_running)
          assert_equal 2, MatchDecision.needing_review.where(finder: ClearDecisionQueue::FINDERS).count
          assert_equal 0, clear_runs.count
        end

        test "apply unflags no-match and superseded fallbacks, never matched or reviewed ones" do
          no_match = decide(@king)
          old_fallback = decide(@king, decided_by: :fallback)
          matched = decide(@king, outcome: :matched, confidence: :medium) # latest
          reviewed = decide(@bachman, reviewed_at: 1.day.ago)
          ClearDecisionQueue.call(apply: true)
          assert_equal [false, false, true, true], [no_match, old_fallback, matched, reviewed].map { |d| d.reload.needs_review }
          assert_nil no_match.reviewed_at
        end

        test "a no-match that is no longer pending is not counted" do
          decide(@king, decided_by: :fallback)
          decide(@bachman, needs_review: false)
          assert_equal 0, ClearDecisionQueue.call.data[:no_match]
        end

        test "a superseded fallback is counted as superseded, a stale non-fallback only as no-match" do
          decide(@king, decided_by: :fallback)
          decide(@king, outcome: :matched, confidence: :certain, decided_by: :identifier, needs_review: false)
          decide(@bachman)
          decide(@bachman, outcome: :matched, confidence: :certain, decided_by: :identifier, needs_review: false)
          data = ClearDecisionQueue.call.data
          assert_equal [1, 1], data.values_at(:no_match, :superseded)
        end

        test "apply re-runs an author whose latest Wikidata decision is a fallback, from the Wikidata step, spaced" do
          decide(@king, decided_by: :fallback)
          decide(@bachman, decided_by: :fallback)
          ClearDecisionQueue.call(apply: true)
          runs = clear_runs.order(:id).to_a
          assert_equal [@king.id, @bachman.id].sort, runs.map(&:enrichable_id)
          assert_equal({"refresh" => true, "allow_research" => false, "skip_ai_if_ran" => true}, runs.first.options)
          gap = runs.second.step(:wikidata).run_after - runs.first.step(:wikidata).run_after
          assert_in_delta ClearDecisionQueue::SPACING, gap, 1
        end

        test "a VIAF fallback re-runs from the VIAF step; an author in both sets runs once, from Wikidata" do
          decide(@bachman, finder: VIAF, decided_by: :fallback)
          decide(@king, decided_by: :fallback)
          decide(@king, finder: VIAF, decided_by: :fallback)
          data = ClearDecisionQueue.call(apply: true).data
          assert_equal [1, 1], data.values_at(:rerun_wikidata, :rerun_viaf)
          assert_equal "viaf", WorkflowRun.find_by(enrichable: @bachman, initiated_by: ClearDecisionQueue::INITIATED_BY).options["start_at"]
          assert_nil WorkflowRun.find_by(enrichable: @king, initiated_by: ClearDecisionQueue::INITIATED_BY).options["start_at"]
        end

        test "a fallback followed by a newer decision is not re-run" do
          decide(@king, decided_by: :fallback)
          decide(@king, outcome: :matched, confidence: :certain, decided_by: :identifier, needs_review: false)
          assert_equal 0, ClearDecisionQueue.call.data[:rerun_wikidata]
        end

        test "a second apply plans no new run and reports the first's runs as already running" do
          decide(@king, decided_by: :fallback)
          ClearDecisionQueue.call(apply: true)
          data = ClearDecisionQueue.call(apply: true).data
          assert_equal [0, 1], data.values_at(:rerun_wikidata, :already_running)
          assert_equal 1, clear_runs.count
        end

        test "an author already running is counted once even when in both sets" do
          decide(@king, decided_by: :fallback)
          decide(@king, finder: VIAF, decided_by: :fallback)
          decide(books_authors(:tolstoy), decided_by: :fallback) # has a running fixture run
          decide(books_authors(:tolstoy), finder: VIAF, decided_by: :fallback)
          data = ClearDecisionQueue.call.data
          assert_equal [1, 0, 1], data.values_at(:rerun_wikidata, :rerun_viaf, :already_running)
          ClearDecisionQueue.call(apply: true)
          assert_equal 1, clear_runs.count
        end

        test "a fallback for a deleted author or a placeholder plans no run and does not raise" do
          ghost = decide(@king, decided_by: :fallback)
          ghost.update_columns(subject_id: ::Books::Author.maximum(:id) + 1)
          decide(books_authors(:excluded_placeholder), decided_by: :fallback)
          assert_equal 0, ClearDecisionQueue.call(apply: true).data[:rerun_wikidata]
          assert_equal 0, clear_runs.count
        end

        test "a reviewed fallback is not re-run and a reviewed no-match is not unflagged" do
          fallback = decide(@king, decided_by: :fallback, reviewed_at: 1.day.ago)
          no_match = decide(@bachman, reviewed_at: 1.day.ago)
          data = ClearDecisionQueue.call(apply: true).data
          assert_equal [0, 0], data.values_at(:rerun_wikidata, :no_match)
          assert_equal [true, true], [fallback, no_match].map { |d| d.reload.needs_review }
        end

        test "decisions of other finders are untouched" do
          other = MatchDecision.create!(finder: "DataImporters::Books::Author::Finder", outcome: :unmatched, confidence: :low,
            decided_by: :ai, needs_review: true, verify: false, query: {}, candidates: [])
          ClearDecisionQueue.call(apply: true)
          assert other.reload.needs_review
        end
      end
    end
  end
end
