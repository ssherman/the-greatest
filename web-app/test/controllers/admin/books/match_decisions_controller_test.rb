require "test_helper"

module Admin
  module Books
    class MatchDecisionsControllerTest < ActionDispatch::IntegrationTest
      setup do
        host! Rails.application.config.domains[:books]
        @admin = users(:admin_user)
        @viewer = users(:books_viewer_user)
        @regular = users(:regular_user)
        @pending = match_decisions(:low_confidence_book_match)
        @sweep = match_decisions(:war_and_peace_sweep)
        @created = match_decisions(:new_book_created)
        @reviewed = match_decisions(:reviewed_book_match)
        @music = match_decisions(:dark_side_album_match)
      end

      def row_ids
        css_select("[data-testid=decision-row]").map { |row| row["data-decision-id"].to_i }
      end

      test "index redirects unauthenticated users and regular users" do
        get admin_books_match_decisions_path
        assert_redirected_to books_root_path

        sign_in_as(@regular, stub_auth: true)
        get admin_books_match_decisions_path
        assert_redirected_to books_root_path
      end

      test "index allows a books domain viewer" do
        sign_in_as(@viewer, stub_auth: true)
        get admin_books_match_decisions_path
        assert_response :success
      end

      test "index defaults to unreviewed decisions needing review, hides verify runs, and scopes to books finders" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_match_decisions_path

        assert_response :success
        ids = row_ids
        assert_includes ids, @pending.id
        assert_includes ids, @created.id
        assert_not_includes ids, @sweep.id, "verify: true rows are hidden by default"
        assert_not_includes ids, @reviewed.id, "reviewed rows are hidden by default"
        assert_not_includes ids, @music.id, "another domain's finder never appears"
      end

      test "verify=include shows sweep rows under reviewed=all" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_match_decisions_path(verify: "include", reviewed: "all")

        assert_includes row_ids, @sweep.id
      end

      test "reviewed=reviewed shows only reviewed rows; reviewed=all shows both" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_match_decisions_path(reviewed: "reviewed")
        assert_equal [@reviewed.id], row_ids

        get admin_books_match_decisions_path(reviewed: "all")
        assert_includes row_ids, @reviewed.id
        assert_includes row_ids, @pending.id
      end

      test "outcome, confidence and decided_by filters narrow the rows" do
        sign_in_as(@admin, stub_auth: true)

        get admin_books_match_decisions_path(outcome: "matched")
        assert_equal [@pending.id], row_ids

        get admin_books_match_decisions_path(outcome: "unmatched")
        assert_equal [@created.id], row_ids

        get admin_books_match_decisions_path(confidence: "medium", reviewed: "all")
        assert_equal [@reviewed.id], row_ids

        get admin_books_match_decisions_path(decided_by: "rule", reviewed: "all", verify: "include")
        assert_equal [@sweep.id, @reviewed.id].sort, row_ids.sort
      end

      test "an unknown filter value is ignored rather than raising" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_match_decisions_path(outcome: "nonsense", reviewed: "bogus", verify: "yes", entity: "cheese")

        assert_response :success
        assert_includes row_ids, @pending.id
      end

      test "entity filter matches the registry label" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_match_decisions_path(entity: "book")
        assert_includes row_ids, @pending.id

        get admin_books_match_decisions_path(entity: "album")
        assert_empty row_ids
      end

      test "rows carry the attributes the filters key on" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_match_decisions_path

        assert_select "[data-testid=decision-row][data-decision-id=?][data-outcome=matched][data-confidence=low][data-decided-by=ai][data-verify=false]", @pending.id.to_s
      end

      test "index accepts a page parameter" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_match_decisions_path(page: 1)
        assert_response :success
      end

      test "a decision made for a book submission lists and shows, naming the submission as its subject" do
        submission = ::Books::BookSubmission.create!(user: @regular, input_method: :title_authors, typed_title: "The Quiet Year",
          typed_author_names: ["Anna Brenner"])
        decision = MatchDecision.create!(finder: "DataImporters::Books::Book::Finder", subject: submission, record: books_books(:got),
          outcome: :unmatched, confidence: :medium, decided_by: :ai, needs_review: true)
        sign_in_as(@admin, stub_auth: true)

        get admin_books_match_decisions_path
        assert_response :success
        assert_includes row_ids, decision.id

        get admin_books_match_decision_path(decision)
        assert_response :success
        assert_select "dd", text: /Books::BookSubmission ##{submission.id}/
      end

      test "recheck of a book submission's unmatched decision excludes the record it created" do
        submission = ::Books::BookSubmission.create!(user: @regular, input_method: :title_authors, typed_title: "The Quiet Year",
          typed_author_names: ["Anna Brenner"])
        decision = MatchDecision.create!(finder: "DataImporters::Books::Book::Finder", subject: submission, record: books_books(:got),
          outcome: :unmatched, confidence: :medium, decided_by: :ai, needs_review: true,
          query: {"title" => "The Quiet Year", "author_names" => ["Anna Brenner"]})
        sign_in_as(@admin, stub_auth: true)
        DataImporters::Books::Book::Finder.any_instance.expects(:call)
          .with { |args| args[:subject] == submission && args[:exclude] == books_books(:got) && args[:verify] == true }
          .returns(DataImporters::Match.new(outcome: :unmatched, confidence: :high, decided_by: :rule, decision: @pending))

        post recheck_admin_books_match_decision_path(decision)

        assert_redirected_to admin_books_match_decision_path(@pending, compare: decision.id)
      end

      test "show renders the decision, its candidates with the selected row marked, and the shared identifier" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_match_decision_path(@pending)

        assert_response :success
        assert_select "[data-testid=candidate-row][data-candidate-index='1'][data-selected=true]"

        get admin_books_match_decision_path(@created)
        assert_select "[data-testid=candidate-row][data-selected=false]"
        assert_select "[data-testid=shared-identifiers]", text: /9780553103540/
      end

      test "show links the candidate's admin page and the record's" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_match_decision_path(@created)

        assert_select "a[href=?]", admin_books_book_path(books_books(:war_and_peace))
        assert_select "a[href=?]", admin_books_book_path(books_books(:got))
      end

      test "show renders the AI chat inline with a link to this domain's AI Chats page" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_match_decision_path(@pending)

        assert_select "[data-testid=ai-chat] a[href=?]", admin_books_ai_chat_path(ai_chats(:general_chat))

        get admin_books_match_decision_path(@sweep)
        assert_select "[data-testid=ai-chat]", count: 0
      end

      test "show renders a compare panel for a re-check" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_match_decision_path(@sweep, compare: @pending.id)

        assert_select "[data-testid=recheck-comparison]"
        assert_select "[data-testid=recheck-comparison] a[href=?]", admin_books_match_decision_path(@pending)
      end

      test "show ignores a compare id from another domain" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_match_decision_path(@sweep, compare: @music.id)

        assert_response :success
        assert_select "[data-testid=recheck-comparison]", count: 0
      end

      test "show 404s for another domain's decision" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_match_decision_path(@music)
        assert_response :not_found
      end

      # ---- review ------------------------------------------------------------

      test "review marks the decision reviewed by the current user with the note" do
        sign_in_as(@admin, stub_auth: true)
        post review_admin_books_match_decision_path(@pending), params: {review_note: "Checked by hand."}

        assert_redirected_to admin_books_match_decision_path(@pending)
        @pending.reload
        assert_equal @admin, @pending.reviewed_by
        assert_equal "Checked by hand.", @pending.review_note
        assert_not_nil @pending.reviewed_at
      end

      test "review records that it came through the admin page" do
        sign_in_as(@admin, stub_auth: true)

        post review_admin_books_match_decision_path(@pending), params: {review_note: "ok"}

        assert @pending.reload.reviewed_via_admin_ui?
      end

      test "via filters the reviewed list to decisions reviewed through that surface" do
        sign_in_as(@admin, stub_auth: true)
        @reviewed.update!(reviewed_via: :api)

        get admin_books_match_decisions_path(reviewed: "reviewed", via: "api")
        assert_equal [@reviewed.id], row_ids

        get admin_books_match_decisions_path(reviewed: "reviewed", via: "admin_ui")
        assert_empty row_ids

        get admin_books_match_decisions_path(reviewed: "all", via: "api")
        assert_equal [@reviewed.id], row_ids
      end

      test "via is ignored on the pending list and when invalid" do
        sign_in_as(@admin, stub_auth: true)
        @reviewed.update!(reviewed_via: :api)

        get admin_books_match_decisions_path(via: "api")
        assert_includes row_ids, @pending.id

        get admin_books_match_decisions_path(reviewed: "reviewed", via: "bogus")
        assert_equal [@reviewed.id], row_ids
      end

      test "review of an already reviewed decision changes nothing" do
        sign_in_as(@admin, stub_auth: true)
        before = [@reviewed.reviewed_at, @reviewed.reviewed_by_id, @reviewed.review_note]

        post review_admin_books_match_decision_path(@reviewed), params: {review_note: "again"}

        assert_redirected_to admin_books_match_decision_path(@reviewed)
        assert_equal before, [@reviewed.reload.reviewed_at, @reviewed.reviewed_by_id, @reviewed.review_note]
      end

      test "a viewer cannot review and sees no action forms" do
        sign_in_as(@viewer, stub_auth: true)

        get admin_books_match_decision_path(@pending)
        assert_select "[data-testid=decision-actions]", count: 0

        post review_admin_books_match_decision_path(@pending), params: {review_note: "nope"}
        assert_redirected_to books_root_path
        assert_nil @pending.reload.reviewed_at
      end

      test "review of another domain's decision 404s" do
        sign_in_as(@admin, stub_auth: true)
        post review_admin_books_match_decision_path(@music)
        assert_response :not_found
      end

      # ---- recheck -----------------------------------------------------------

      test "recheck runs the finder with verify on, excluding a sweep decision's subject, and shows the new decision beside the old" do
        sign_in_as(@admin, stub_auth: true)
        book = books_books(:war_and_peace)
        new_decision = @pending
        DataImporters::Books::Book::Finder.any_instance.expects(:call).with do |args|
          args[:query].is_a?(DataImporters::Books::Book::ImportQuery) &&
            args[:query].title == "War and Peace" && args[:query].author_names == ["Leo Tolstoy"] &&
            args[:verify] == true && args[:subject] == book && args[:exclude] == book
        end.returns(DataImporters::Match.new(outcome: :unmatched, confidence: :high, decided_by: :rule, reason: "No candidates.", decision: new_decision))

        post recheck_admin_books_match_decision_path(@sweep)

        assert_redirected_to admin_books_match_decision_path(new_decision, compare: @sweep.id)
      end

      test "recheck of an unmatched import excludes the record it created" do
        sign_in_as(@admin, stub_auth: true)
        DataImporters::Books::Book::Finder.any_instance.expects(:call)
          .with { |args|
            args[:query].is_a?(DataImporters::Books::Book::ImportQuery) && args[:query].title == "Game of Thrones" &&
              args[:query].isbn13 == ["9780553103540"] && args[:verify] == true &&
              args[:subject].nil? && args[:exclude] == books_books(:got)
          }
          .returns(DataImporters::Match.new(outcome: :matched, record: books_books(:war_and_peace), confidence: :high, decided_by: :ai, decision: @pending))

        post recheck_admin_books_match_decision_path(@created)

        assert_redirected_to admin_books_match_decision_path(@pending, compare: @created.id)
      end

      test "recheck of a matched import excludes nothing" do
        sign_in_as(@admin, stub_auth: true)
        DataImporters::Books::Book::Finder.any_instance.expects(:call)
          .with { |args|
            args[:query].is_a?(DataImporters::Books::Book::ImportQuery) && args[:query].title == "War & Peace" &&
              args[:verify] == true && args[:subject].nil? && args[:exclude].nil?
          }
          .returns(DataImporters::Match.new(outcome: :matched, record: books_books(:war_and_peace), confidence: :certain, decided_by: :identifier, decision: @sweep))

        post recheck_admin_books_match_decision_path(@pending)

        assert_redirected_to admin_books_match_decision_path(@sweep, compare: @pending.id)
      end

      test "a viewer cannot recheck" do
        sign_in_as(@viewer, stub_auth: true)
        DataImporters::Books::Book::Finder.any_instance.expects(:call).never

        post recheck_admin_books_match_decision_path(@pending)
        assert_redirected_to books_root_path
      end

      # ---- merge into candidate N -------------------------------------------

      test "show offers Merge into candidate N for an unmatched decision with a created record, posting to the candidate's execute_action with the created record as source" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_match_decision_path(@created)

        target = books_books(:war_and_peace)
        assert_select "[data-testid=merge-into-candidate][data-candidate-index='1']" do
          assert_select "form[data-testid=merge-form][action=?][data-turbo=false]", execute_action_admin_books_book_path(target) do
            assert_select "input[name=action_name][value=MergeBook]"
            assert_select "input[name=source_book_id][value=?]", books_books(:got).id.to_s
            assert_select "input[type=checkbox][name=confirm_merge][required]"
          end
        end
      end

      test "show offers no merge for a matched decision or a sweep decision" do
        sign_in_as(@admin, stub_auth: true)

        get admin_books_match_decision_path(@pending)
        assert_select "[data-testid=merge-into-candidate]", count: 0

        get admin_books_match_decision_path(@sweep)
        assert_select "[data-testid=merge-into-candidate]", count: 0

        # @created's candidate (war_and_peace) differs from its record (got), so
        # only decision.unmatched? turning false hides it here -- pins that guard
        # on its own, unlike @pending above where self-exclusion would hide the
        # candidate regardless.
        @created.update!(outcome: :matched)
        get admin_books_match_decision_path(@created)
        assert_select "[data-testid=merge-into-candidate]", count: 0
      end

      test "show excludes a candidate that is the decision's own record but keeps a different one" do
        sign_in_as(@admin, stub_auth: true)
        got = books_books(:got)
        self_candidate = {
          "record_type" => "Books::Book", "record_id" => got.id,
          "sources" => ["opensearch"], "scores" => {}, "evidence" => {}
        }
        @created.update!(candidates: [self_candidate] + @created.candidates)

        get admin_books_match_decision_path(@created)

        # Index 1 is the self-referencing candidate (record_id == got.id ==
        # decision.record_id): the self-exclusion clause (target.id !=
        # decision.record_id) hides it. Index 2 is war_and_peace, which still
        # renders -- proving the guard excludes only the self match, not every
        # candidate.
        assert_select "[data-testid=merge-into-candidate][data-candidate-index='1']", count: 0
        assert_select "[data-testid=merge-into-candidate][data-candidate-index='2']"
      end

      test "show offers Re-check for a books decision" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_match_decision_path(@pending)

        assert_select "form[data-testid=recheck-form][action=?]", recheck_admin_books_match_decision_path(@pending)
      end

      test "an editor with write but no delete permission sees the review form but no merge form" do
        @regular.domain_roles.create!(domain: :books, permission_level: :editor)
        sign_in_as(@regular, stub_auth: true)

        get admin_books_match_decision_path(@created)

        assert_response :success
        assert_select "form[data-testid=review-form]"
        assert_select "[data-testid=merge-into-candidate]", count: 0
      end

      test "show offers no merge when the decision has no record" do
        @created.update!(record: nil)
        sign_in_as(@admin, stub_auth: true)

        get admin_books_match_decision_path(@created)

        assert_response :success
        assert_select "[data-testid=merge-into-candidate]", count: 0
      end

      test "verify=include still hides a row that is not flagged needing review" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_match_decisions_path(verify: "include")

        ids = row_ids
        assert_not_includes ids, @sweep.id, "war_and_peace_sweep has needs_review: false"
        assert_includes ids, @pending.id
      end

      test "a Wikidata link decision, with no local record and only external candidates, shows, filters and refuses re-check" do
        decision = ::MatchDecision.create!(
          finder: "Services::Books::Authors::ResolveWikidata", subject: books_authors(:tolstoy), record: nil,
          outcome: :matched, confidence: :medium, decided_by: :ai, needs_review: true,
          query: {"name" => "Leo Tolstoy", "open_library_author_key" => ["OL26783A"]},
          candidates: [{
            "record_type" => nil, "record_id" => nil, "external_source" => "wikidata", "external_key" => "Q7243",
            "sources" => ["name_search"], "scores" => {},
            "evidence" => {"external_title" => "Leo Tolstoy", "external_year" => 1828, "matched_identifier" => {"type" => "books_author_openlibrary_id", "value" => "OL26783A"}}
          }],
          selected_index: 1, reason: "Works and years match."
        )
        sign_in_as(@admin, stub_auth: true)

        get admin_books_match_decision_path(decision)
        assert_response :success

        get admin_books_match_decisions_path(entity: "wikidata-link")
        assert_equal [decision.id], row_ids

        post recheck_admin_books_match_decision_path(decision)
        assert_redirected_to admin_books_match_decision_path(decision)
      end

      test "a VIAF link decision shows, filters and refuses re-check" do
        decision = ::MatchDecision.create!(
          finder: "Services::Books::Authors::ResolveViaf", subject: books_authors(:tolstoy), record: nil,
          outcome: :matched, confidence: :high, decided_by: :rule, needs_review: false,
          query: {"name" => "Leo Tolstoy", "viaf" => []},
          candidates: [{
            "record_type" => nil, "record_id" => nil, "external_source" => "viaf", "external_key" => "96987389",
            "sources" => ["name_search"], "scores" => {},
            "evidence" => {"external_title" => "Leo Tolstoy", "external_year" => 1828, "agency_count" => 44}
          }],
          selected_index: 1, reason: "The only VIAF person named Leo Tolstoy, born 1828 as ours."
        )
        sign_in_as(@admin, stub_auth: true)

        get admin_books_match_decision_path(decision)
        assert_response :success

        # needs_review is false, so the index's default reviewed: "pending" scope would hide
        # this row regardless of the entity filter; reviewed: "all" lists every decision.
        get admin_books_match_decisions_path(entity: "viaf-link", reviewed: "all")
        assert_equal [decision.id], row_ids

        post recheck_admin_books_match_decision_path(decision)
        assert_redirected_to admin_books_match_decision_path(decision)
      end

      # ---- reject link --------------------------------------------------------

      def link_decision(finder: "Services::Books::Authors::ResolveWikidata", outcome: :matched)
        ::MatchDecision.create!(
          finder: finder, subject: books_authors(:tolstoy), record: nil, outcome: outcome, confidence: :medium,
          decided_by: :ai, needs_review: true, query: {"name" => "Leo Tolstoy"},
          candidates: [{"record_type" => nil, "record_id" => nil, "external_source" => "wikidata", "external_key" => "Q7243",
                        "sources" => ["name_search"], "scores" => {}, "evidence" => {"external_title" => "Leo Tolstoy"}}],
          selected_index: (outcome == :matched) ? 1 : nil, reason: "Works match."
        )
      end

      test "an admin rejects a link: the decision is rejected and the author's Wikidata step queued again" do
        decision = link_decision
        stub_workflow_dispatch
        sign_in_as(@admin, stub_auth: true)

        post reject_admin_books_match_decision_path(decision)

        assert_redirected_to admin_books_match_decision_path(decision)
        assert decision.reload.verdict_rejected?
        assert_equal @admin, decision.reviewed_by
        assert decision.reviewed_via_admin_ui?
        assert_equal [true, "reject_external_link"],
          WorkflowRun.running.find_by!(enrichable: books_authors(:tolstoy)).then { |run| [run.options["refresh"], run.initiated_by] }
      end

      test "show offers Reject link only on a matched, unrejected link decision" do
        sign_in_as(@admin, stub_auth: true)

        get admin_books_match_decision_path(link_decision)
        assert_select "[data-testid=reject-form]", count: 1

        rejected = link_decision.tap { |decision| decision.update!(verdict: :rejected) }
        get admin_books_match_decision_path(rejected)
        assert_select "[data-testid=reject-form]", count: 0

        get admin_books_match_decision_path(link_decision(outcome: :unmatched))
        assert_select "[data-testid=reject-form]", count: 0

        get admin_books_match_decision_path(@pending)
        assert_select "[data-testid=reject-form]", count: 0
      end

      test "a books editor, who can write but not delete, cannot reject and is not offered it" do
        editor = users(:regular_user)
        DomainRole.create!(user: editor, domain: :books, permission_level: :editor)
        decision = link_decision
        ::Books::Authors::WikidataJob.expects(:perform_in).never
        sign_in_as(editor, stub_auth: true)

        get admin_books_match_decision_path(decision)
        assert_select "[data-testid=reject-form]", count: 0

        post reject_admin_books_match_decision_path(decision)
        assert_redirected_to books_root_path
        assert_nil decision.reload.verdict
      end

      test "a viewer cannot reject" do
        decision = link_decision
        sign_in_as(@viewer, stub_auth: true)

        post reject_admin_books_match_decision_path(decision)

        assert_redirected_to books_root_path
        assert_nil decision.reload.verdict
      end

      test "rejecting a book finder's decision is refused and changes nothing" do
        sign_in_as(@admin, stub_auth: true)

        post reject_admin_books_match_decision_path(@pending)

        assert_redirected_to admin_books_match_decision_path(@pending)
        assert_nil @pending.reload.verdict
        assert flash[:alert].present?
      end

      test "a refused reject (already rejected) redirects with an alert" do
        decision = link_decision.tap { |link| link.update!(verdict: :rejected) }
        ::Books::Authors::WikidataJob.expects(:perform_in).never
        sign_in_as(@admin, stub_auth: true)

        post reject_admin_books_match_decision_path(decision)

        assert_redirected_to admin_books_match_decision_path(decision)
        assert flash[:alert].present?
      end

      def rejected_link_decision
        stub_workflow_dispatch
        books_authors(:tolstoy).identifiers.create!(identifier_type: "books_author_wikidata_qid", value: "Q7243")
        decision = link_decision
        assert ::Services::Books::Authors::RejectExternalLink.call(decision: decision, user: @admin).success?
        decision.reload
      end

      test "an admin restores a rejected link: the identifier is back and the decision confirmed" do
        decision = rejected_link_decision
        sign_in_as(@admin, stub_auth: true)

        post restore_admin_books_match_decision_path(decision)

        assert_redirected_to admin_books_match_decision_path(decision)
        assert decision.reload.verdict_confirmed?
        assert books_authors(:tolstoy).identifiers.exists?(identifier_type: "books_author_wikidata_qid", value: "Q7243")
        assert flash[:notice].present?
      end

      test "show offers Restore link only on a rejected link decision" do
        sign_in_as(@admin, stub_auth: true)

        get admin_books_match_decision_path(rejected_link_decision)
        assert_select "[data-testid=restore-form]", count: 1
        assert_select "[data-testid=reject-form]", count: 0

        get admin_books_match_decision_path(link_decision)
        assert_select "[data-testid=restore-form]", count: 0
      end

      test "a books editor cannot restore and is not offered it" do
        editor = users(:regular_user)
        DomainRole.create!(user: editor, domain: :books, permission_level: :editor)
        decision = rejected_link_decision
        sign_in_as(editor, stub_auth: true)

        get admin_books_match_decision_path(decision)
        assert_select "[data-testid=restore-form]", count: 0

        post restore_admin_books_match_decision_path(decision)
        assert_redirected_to books_root_path
        assert decision.reload.verdict_rejected?
      end

      test "a viewer cannot restore" do
        decision = rejected_link_decision
        sign_in_as(@viewer, stub_auth: true)

        post restore_admin_books_match_decision_path(decision)

        assert_redirected_to books_root_path
        assert decision.reload.verdict_rejected?
      end

      test "restoring a decision that is not rejected redirects with an alert and changes nothing" do
        stub_workflow_dispatch
        decision = link_decision
        sign_in_as(@admin, stub_auth: true)

        post restore_admin_books_match_decision_path(decision)

        assert_redirected_to admin_books_match_decision_path(decision)
        assert flash[:alert].present?
        assert_nil decision.reload.verdict
      end

      test "restoring a book finder's decision is refused" do
        sign_in_as(@admin, stub_auth: true)

        post restore_admin_books_match_decision_path(@pending)

        assert_redirected_to admin_books_match_decision_path(@pending)
        assert flash[:alert].present?
      end

      # ---- needs a person ------------------------------------------------------

      def hand_to_a_person(decision, reason: "Two people share this name.")
        decision.update!(needs_human_at: 2.days.ago, needs_human_reason: reason)
        decision
      end

      test "reviewed=needs_human lists only waiting decisions, and the default list leaves them out" do
        hand_to_a_person(@pending)
        sign_in_as(@admin, stub_auth: true)

        get admin_books_match_decisions_path(reviewed: "needs_human")
        assert_equal [@pending.id], row_ids

        get admin_books_match_decisions_path
        assert_not_includes row_ids, @pending.id
        assert_includes row_ids, @created.id
      end

      test "the Review filter offers Needs a person on books" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_match_decisions_path

        assert_select "select[name=reviewed] option[value=needs_human]", count: 1
      end

      test "return_to_queue puts a waiting decision back" do
        hand_to_a_person(@pending)
        sign_in_as(@admin, stub_auth: true)

        post return_to_queue_admin_books_match_decision_path(@pending)

        assert_redirected_to admin_books_match_decision_path(@pending)
        assert_nil @pending.reload.needs_human_at
        assert flash[:alert].blank?
      end

      test "return_to_queue on a decision that is not waiting redirects with an alert and changes nothing" do
        sign_in_as(@admin, stub_auth: true)

        assert_no_changes -> { @pending.reload.attributes } do
          post return_to_queue_admin_books_match_decision_path(@pending)
        end

        assert_redirected_to admin_books_match_decision_path(@pending)
        assert flash[:alert].present?
      end

      test "a books viewer cannot return a decision to the queue" do
        hand_to_a_person(@pending)
        sign_in_as(@viewer, stub_auth: true)

        post return_to_queue_admin_books_match_decision_path(@pending)

        assert_redirected_to books_root_path
        assert_not_nil @pending.reload.needs_human_at
      end

      test "a reason with markup is shown as text" do
        markup = "<script>alert(1)</script>"
        hand_to_a_person(@pending, reason: markup)
        sign_in_as(@admin, stub_auth: true)

        get admin_books_match_decisions_path(reviewed: "needs_human")
        assert_response :success
        assert_not_includes response.body, markup

        get admin_books_match_decision_path(@pending)
        assert_response :success
        assert_not_includes response.body, markup
        assert_includes response.body, ERB::Util.html_escape(markup)
      end

      test "show gives a waiting decision a notice and Return to queue for writers only" do
        hand_to_a_person(@pending)
        sign_in_as(@admin, stub_auth: true)
        get admin_books_match_decision_path(@pending)
        assert_select "[data-testid=needs-human-badge]", count: 1
        assert_select "[data-testid=return-to-queue]", count: 1

        sign_in_as(@viewer, stub_auth: true)
        get admin_books_match_decision_path(@pending)
        assert_select "[data-testid=needs-human-badge]", count: 1
        assert_select "[data-testid=return-to-queue]", count: 0

        get admin_books_match_decision_path(@created)
        assert_select "[data-testid=needs-human-badge]", count: 0
      end

      test "review, re-check and reject are still offered on a waiting decision" do
        hand_to_a_person(@pending)
        sign_in_as(@admin, stub_auth: true)

        get admin_books_match_decision_path(@pending)
        assert_select "[data-testid=review-form]", count: 1
        assert_select "[data-testid=recheck-form]", count: 1

        link = hand_to_a_person(link_decision)
        get admin_books_match_decision_path(link)
        assert_select "[data-testid=reject-form]", count: 1

        post review_admin_books_match_decision_path(@pending)
        assert_redirected_to admin_books_match_decision_path(@pending)
        assert_not_nil @pending.reload.reviewed_at

        get admin_books_match_decisions_path(reviewed: "needs_human")
        assert_not_includes row_ids, @pending.id
      end

      test "an open decision an agent holds renders, with and without a claimer" do
        sign_in_as(@admin, stub_auth: true)

        @pending.update!(lease_expires_at: 30.minutes.from_now, lease_token: "t", claimed_by: @admin)
        assert @pending.held?
        get admin_books_match_decision_path(@pending)
        assert_response :success
        assert_select "[data-testid=agent-holding]", count: 1

        @pending.update!(claimed_by: nil)
        get admin_books_match_decision_path(@pending)
        assert_response :success
        assert_select "[data-testid=agent-holding]", count: 1
        get admin_books_match_decisions_path
        assert_response :success
      end
    end
  end
end
