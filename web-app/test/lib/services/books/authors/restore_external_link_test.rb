# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module Authors
      class RestoreExternalLinkTest < ActiveSupport::TestCase
        def setup
          @author = ::Books::Author.create!(name: "Restore Link Author")
          @user = users(:admin_user)
          stub_workflow_dispatch
          ::Workflows::Books::AuthorEnrichment.stubs(:start)
        end

        def decision(finder, key, outcome: :matched)
          ::MatchDecision.create!(
            finder: finder, subject: @author, outcome: outcome, confidence: :medium, decided_by: :ai, needs_review: true,
            candidates: [{"external_source" => "x", "external_key" => key}], selected_index: (outcome == :matched) ? 1 : nil
          )
        end

        def ledger(kind, decision, facts)
          @author.enrichments.create!(kind: kind, provider: "test", outcome: :applied, reason: "matched", facts: facts,
            match_decision: decision)
        end

        def filled(value, **extra) = {"value" => value, "applied" => true, "reason" => "filled"}.merge(extra.stringify_keys)

        def hold(type, value) = @author.identifiers.create!(identifier_type: type, value: value)

        def viaf_decision(key, qid:)
          ::MatchDecision.create!(
            finder: ResolveViaf.name, subject: @author, outcome: :matched, confidence: :medium, decided_by: :ai,
            needs_review: true, candidates: [{"external_source" => "viaf", "external_key" => key, "evidence" => {"wikidata_qid" => qid}}],
            selected_index: 1
          )
        end

        def reject(target) = RejectExternalLink.call(decision: target, user: @user)

        def restore(target) = RestoreExternalLink.call(decision: target, user: @user)

        def expect_rerun(times: 1, options: {refresh: true})
          ::Workflows::Books::AuthorEnrichment.expects(:start)
            .with(@author, initiated_by: "restore_external_link", options: options, start_after: anything, supersede: true)
            .times(times)
        end

        def rejected_viaf(key = "5391")
          target = viaf_decision(key, qid: "Q0")
          hold(:books_author_viaf, key)
          assert reject(target).success?
          @author.reload
          target.reload
        end

        test "restores a rejected VIAF link: confirmed, reviewed, identifier back as admin, re-run planned" do
          target = rejected_viaf
          ::Workflows::Books::AuthorEnrichment.unstub(:start)
          expect_rerun(options: {refresh: true, start_at: "viaf"})

          result = restore(target)

          assert result.success?
          assert target.reload.verdict_confirmed?
          assert_equal "Link restored. Earlier note: Link rejected.", target.review_note
          assert_equal @user, target.reviewed_by
          held = @author.reload.identifiers.find_by!(identifier_type: :books_author_viaf)
          assert_equal "5391", held.value
          assert held.source_admin?
          assert_equal [target], result.data[:decisions]
          assert_equal held, result.data[:identifier]
          assert_not RejectedRecords.new(@author).include?(:viaf, "5391")
        end

        # A Wikidata step that matches skips the VIAF step (AuthorEnrichment),
        # so a VIAF restore starts the run at VIAF or its facts never come back.
        test "a VIAF restore plans a run whose VIAF step runs even when the author holds a Wikidata link" do
          hold(:books_author_wikidata_qid, "Q77")
          target = rejected_viaf
          ::Workflows::Books::AuthorEnrichment.unstub(:start)

          assert restore(target).success?

          run = ::WorkflowRun.running.find_by!(enrichable: @author)
          assert_equal ["restore_external_link", "viaf", ::Workflows::Planner::NOT_REQUESTED],
            [run.initiated_by, run.options["start_at"], run.step(:wikidata).outcome]
          assert_nil run.step(:viaf).outcome
        end

        test "a Wikidata restore plans a run from the Wikidata step" do
          target = decision(ResolveWikidata.name, "Q5")
          hold(:books_author_wikidata_qid, "Q5")
          assert reject(target).success?
          ::Workflows::Books::AuthorEnrichment.unstub(:start)

          assert restore(target.reload).success?

          run = ::WorkflowRun.running.find_by!(enrichable: @author)
          assert_nil run.options["start_at"]
          assert_nil run.step(:wikidata).outcome
        end

        test "lifts the ban on every id of the item" do
          current = decision(ResolveWikidata.name, "Q2")
          older = decision(ResolveWikidata.name, "Q1")
          hold(:books_author_wikidata_qid, "Q2")
          ledger(EnrichFromWikidata::KIND, current, "wikidata_qid" => filled("Q2", redirected_from: ["Q1"]))
          assert reject(current).success?
          assert older.reload.verdict_rejected?

          result = restore(current.reload)

          assert result.success?
          assert_equal current, result.data[:decisions].first
          assert older.reload.verdict_confirmed?
          assert current.reload.verdict_confirmed?
          bans = RejectedRecords.new(@author.reload)
          assert_not bans.include?(:wikidata, "Q1")
          assert_not bans.include?(:wikidata, "Q2")
          assert_equal ["Q2"], @author.identifiers.where(identifier_type: :books_author_wikidata_qid).pluck(:value)
        end

        test "restores same-key VIAF siblings" do
          first = viaf_decision("5391", qid: "Q0")
          second = viaf_decision("5391", qid: "Q0")
          assert reject(first).success?

          assert restore(first.reload).success?

          assert first.reload.verdict_confirmed?
          assert second.reload.verdict_confirmed?
        end

        test "leaves the other finder's decisions rejected" do
          viaf = viaf_decision("5391", qid: "Q9")
          wikidata = decision(ResolveWikidata.name, "Q9")
          ledger(EnrichFromViaf::KIND, viaf, "wikidata_qid" => filled("Q9"))
          assert reject(viaf).success?
          assert wikidata.reload.verdict_rejected?

          assert restore(viaf.reload).success?

          assert wikidata.reload.verdict_rejected?
          assert RejectedRecords.new(@author.reload).include?(:wikidata, "Q9")
        end

        test "restores a pre-merge decision and the same-key sibling its newer decision swept" do
          older = decision(ResolveWikidata.name, "Q1")
          merged = decision(ResolveWikidata.name, "Q2")
          plain = decision(ResolveWikidata.name, "Q2")
          ledger(EnrichFromWikidata::KIND, merged, "wikidata_qid" => filled("Q2", redirected_from: ["Q1"]))
          assert reject(older).success?
          assert [older, merged, plain].all? { |target| target.reload.verdict_rejected? }

          assert restore(older.reload).success?

          assert [older, merged, plain].all? { |target| target.reload.verdict_confirmed? }
          bans = RejectedRecords.new(@author.reload)
          assert_not bans.include?(:wikidata, "Q1")
          assert_not bans.include?(:wikidata, "Q2")
        end

        test "restores a plain decision, the redirecting sibling and the older decision it names" do
          older = decision(ResolveWikidata.name, "Q1")
          plain = decision(ResolveWikidata.name, "Q2")
          merged = decision(ResolveWikidata.name, "Q2")
          ledger(EnrichFromWikidata::KIND, merged, "wikidata_qid" => filled("Q2", redirected_from: ["Q1"]))
          assert reject(plain).success?
          assert [older, merged, plain].all? { |target| target.reload.verdict_rejected? }

          assert restore(plain.reload).success?

          assert [older, merged, plain].all? { |target| target.reload.verdict_confirmed? }
          bans = RejectedRecords.new(@author.reload)
          assert_not bans.include?(:wikidata, "Q1")
          assert_not bans.include?(:wikidata, "Q2")
        end

        test "a confirmed decision whose author holds its key is a conflict, not an invalid" do
          target = viaf_decision("5391", qid: "Q0")
          hold(:books_author_viaf, "5391")
          ::Workflows::Books::AuthorEnrichment.expects(:start).never

          result = restore(target)

          refute result.success?
          assert_equal :conflict, result.data[:code]
          assert_equal 1, @author.identifiers.count
        end

        test "refuses a decision that is not rejected" do
          target = viaf_decision("5391", qid: "Q0")
          ::Workflows::Books::AuthorEnrichment.expects(:start).never

          result = restore(target)

          refute result.success?
          assert_equal :conflict, result.data[:code]
          assert_not @author.identifiers.exists?
        end

        test "refuses when the author holds another id of that type" do
          target = rejected_viaf
          hold(:books_author_viaf, "8888")
          ::Workflows::Books::AuthorEnrichment.expects(:start).never

          result = restore(target)

          refute result.success?
          assert_equal :invalid, result.data[:code]
          assert(result.errors.any? { |message| message.include?("VIAF 8888") && message.exclude?("books_author_viaf") })
          assert target.reload.verdict_rejected?
        end

        test "refuses when another author holds the id" do
          target = rejected_viaf
          other = ::Books::Author.create!(name: "Other Holder")
          other.identifiers.create!(identifier_type: :books_author_viaf, value: "5391")
          ::Workflows::Books::AuthorEnrichment.expects(:start).never

          result = restore(target)

          refute result.success?
          assert_equal :invalid, result.data[:code]
          assert(result.errors.any? { |message| message.include?(other.id.to_s) })
          assert target.reload.verdict_rejected?
        end

        test "refuses an unmatched decision and a decision of another finder" do
          unmatched = decision(ResolveWikidata.name, "Q1", outcome: :unmatched)
          other = decision("Services::Books::Authors::Other", "Q1")

          [unmatched, other].each do |target|
            result = restore(target)

            refute result.success?
            assert_equal :invalid, result.data[:code]
          end
        end

        test "refuses when the subject is no longer an author" do
          target = rejected_viaf
          target.update_columns(subject_type: "Books::Book", subject_id: books_books(:war_and_peace).id)

          result = restore(target.reload)

          refute result.success?
          assert_equal :invalid, result.data[:code]
        end
      end
    end
  end
end
