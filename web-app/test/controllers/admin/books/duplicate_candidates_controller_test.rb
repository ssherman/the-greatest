require "test_helper"

module Admin
  module Books
    class DuplicateCandidatesControllerTest < ActionDispatch::IntegrationTest
      setup do
        host! Rails.application.config.domains[:books]
        @admin = users(:admin_user)
        @viewer = users(:books_viewer_user)
        @pending = duplicate_candidates(:books_pending_pair)
        @dismissed = duplicate_candidates(:books_dismissed_pair)
        @games_pair = duplicate_candidates(:resident_evil_4_pair)
        @got = books_books(:got)
        @clash = books_books(:clash)
      end

      def pair_ids
        css_select("[data-testid=pair-row]").map { |row| row["data-pair-id"].to_i }
      end

      def merged_pair(a, b, via)
        ids = [books_books(a).id, books_books(b).id].sort
        DuplicateCandidate.create!(item_type: "Books::Book", item_a_id: ids[0], item_b_id: ids[1],
          source: :human, status: :merged, resolved_at: Time.current, resolved_by: @admin, resolved_via: via)
      end

      test "index renders for admins" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_duplicate_candidates_path
        assert_response :success
      end

      test "index redirects unauthenticated users" do
        get admin_books_duplicate_candidates_path
        assert_redirected_to books_root_path
      end

      test "index defaults to pending books pairs only" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_duplicate_candidates_path

        assert_response :success
        assert_equal [@pending.id], pair_ids
        assert_select "[data-testid=pair-row][data-item-type='Books::Book'][data-status=pending]"
      end

      test "pending pairs naming a book the re-import is emptying are hidden, and shown on request" do
        ::Books::RepairVerdict.create!(kind: :reimport_mixed, subject_key: "reimport:mixed:#{@pending.item_a_id}",
          payload: {"book_id" => @pending.item_a_id}, decided_by: :rule, status: :approved)
        sign_in_as(@admin, stub_auth: true)

        get admin_books_duplicate_candidates_path
        assert_response :success
        assert_empty pair_ids

        get admin_books_duplicate_candidates_path(rebuilding: "1")
        assert_response :success
        assert_equal [@pending.id], pair_ids
      end

      test "status filter shows dismissed pairs; an unknown status falls back to pending" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_duplicate_candidates_path(status: "not_duplicate")
        assert_equal [@dismissed.id], pair_ids

        get admin_books_duplicate_candidates_path(status: "merged")
        assert_empty pair_ids

        get admin_books_duplicate_candidates_path(status: "bogus")
        assert_equal [@pending.id], pair_ids
      end

      test "via narrows a resolved tab to pairs resolved that way; unknown via is ignored" do
        sign_in_as(@admin, stub_auth: true)
        via_api = merged_pair(:got, :cannery_row, :api)
        via_ui = merged_pair(:clash, :war_and_peace, :admin_ui)

        get admin_books_duplicate_candidates_path(status: "merged", via: "api")
        assert_response :success
        assert_equal [via_api.id], pair_ids

        get admin_books_duplicate_candidates_path(status: "merged", via: "admin_ui")
        assert_equal [via_ui.id], pair_ids

        get admin_books_duplicate_candidates_path(status: "merged", via: "bogus")
        assert_equal [via_api.id, via_ui.id].sort, pair_ids.sort

        get admin_books_duplicate_candidates_path(status: "pending", via: "api")
        assert_equal [@pending.id], pair_ids
      end

      test "index reports counts per status for this domain" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_duplicate_candidates_path

        assert_select "[data-testid=status-count-pending]", text: DuplicateCandidate.where(item_type: "Books::Book", status: :pending).count.to_s
        assert_select "[data-testid=status-count-not_duplicate]", text: DuplicateCandidate.where(item_type: "Books::Book", status: :not_duplicate).count.to_s
      end

      test "a pair renders both records side by side with links to their admin pages" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_duplicate_candidates_path

        a, b = [@got, @clash].sort_by(&:id)
        assert_select "[data-testid=pair-side][data-side=A][data-record-id=?]", a.id.to_s do
          assert_select "a[href=?]", admin_books_book_path(a)
        end
        assert_select "[data-testid=pair-side][data-side=B][data-record-id=?]", b.id.to_s do
          assert_select "a[href=?]", admin_books_book_path(b)
        end
        assert_select "[data-testid=pair-row][data-pair-id=?] a[href=?]", @pending.id.to_s, admin_books_match_decision_path(@pending.match_decision)
      end

      test "a pending pair offers both merge directions through this page's merge endpoint, each naming the records it shows" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_duplicate_candidates_path(page: 1)

        a, b = [@got, @clash].sort_by(&:id)
        assert_select "[data-testid=merge-a-into-b] form[data-testid=merge-form][action=?]", merge_admin_books_duplicate_candidate_path(@pending) do
          assert_select "input[name=source_id][value=?]", a.id.to_s
          assert_select "input[name=target_id][value=?]", b.id.to_s
          assert_select "input[name=return_to][value=?]", admin_books_duplicate_candidates_path(page: 1)
          assert_select "input[type=checkbox][name=confirm_merge][required]"
        end
        assert_select "[data-testid=merge-b-into-a] form[data-testid=merge-form]" do
          assert_select "input[name=source_id][value=?]", b.id.to_s
          assert_select "input[name=target_id][value=?]", a.id.to_s
        end
        assert_select "form[data-testid=dismiss-form] input[name=return_to][value=?]", admin_books_duplicate_candidates_path(page: 1)
      end

      test "the index morphs on refresh and keeps the scroll position" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_duplicate_candidates_path

        assert_select "meta[name=turbo-refresh-method][content=morph]"
        assert_select "meta[name=turbo-refresh-scroll][content=preserve]"
      end

      test "a page holds up to 100 pairs" do
        sign_in_as(@admin, stub_auth: true)
        now = Time.current
        DuplicateCandidate.insert_all((1..100).map { |i|
          {item_type: "Books::Book", item_a_id: 900_000_000 + i, item_b_id: 950_000_000 + i, source: 4, status: 0, evidence: {}, created_at: now, updated_at: now}
        })

        get admin_books_duplicate_candidates_path
        assert_equal 100, pair_ids.size

        get admin_books_duplicate_candidates_path(page: 2)
        assert_equal 1, pair_ids.size
      end

      test "a page past the end redirects to the last page, keeping the status" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_duplicate_candidates_path(status: "pending", page: 3)

        assert_redirected_to admin_books_duplicate_candidates_path(status: "pending", page: 1)
      end

      # ---- needs a person, and return to queue -------------------------------------

      def hand_to_a_person(pair, reason: "Agents could not tell these apart.")
        pair.update!(needs_human_at: 2.days.ago, needs_human_reason: reason)
        pair
      end

      def tab_ids
        css_select("[data-testid^=status-tab-]").map { |tab| tab["data-testid"].delete_prefix("status-tab-") }
      end

      test "status=needs_human lists only waiting pairs, and the default tab and its count leave them out" do
        hand_to_a_person(@pending)
        sign_in_as(@admin, stub_auth: true)

        get admin_books_duplicate_candidates_path(status: "needs_human")
        assert_equal [@pending.id], pair_ids
        assert_select "[data-testid=status-count-needs_human]", text: "1"

        get admin_books_duplicate_candidates_path
        assert_empty pair_ids
        assert_select "[data-testid=status-count-pending]", text: "0"
      end

      test "the Needs a person tab sits right after Pending" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_duplicate_candidates_path

        assert_equal %w[pending needs_human merged not_duplicate], tab_ids
      end

      test "a pair both waiting and being rebuilt shows under Needs a person only and is not in the hidden count" do
        hand_to_a_person(@pending)
        ::Books::RepairVerdict.create!(kind: :reimport_mixed, subject_key: "reimport:mixed:#{@pending.item_a_id}",
          payload: {"book_id" => @pending.item_a_id}, decided_by: :rule, status: :approved)
        sign_in_as(@admin, stub_auth: true)

        get admin_books_duplicate_candidates_path(status: "needs_human")
        assert_equal [@pending.id], pair_ids

        get admin_books_duplicate_candidates_path
        assert_empty pair_ids
        assert_select "[data-testid=being-rebuilt-notice]", count: 0
        assert_select "[data-testid=status-count-pending]", text: "0"

        get admin_books_duplicate_candidates_path(rebuilding: "1")
        assert_empty pair_ids
      end

      test "a waiting pair shows its reason as text, with merge and dismiss still offered and Return to queue for writers" do
        markup = "<script>alert(1)</script>"
        hand_to_a_person(@pending, reason: markup)
        sign_in_as(@admin, stub_auth: true)

        get admin_books_duplicate_candidates_path(status: "needs_human")
        assert_response :success
        assert_not_includes response.body, markup
        assert_includes response.body, ERB::Util.html_escape(markup)
        assert_select "[data-testid=needs-human-reason]", count: 1
        assert_select "form[data-testid=dismiss-form]", count: 1
        assert_select "form[data-testid=merge-form]", count: 2
        assert_select "form[data-testid=return-to-queue-form][action=?]", return_to_queue_admin_books_duplicate_candidate_path(@pending)

        sign_in_as(@viewer, stub_auth: true)
        get admin_books_duplicate_candidates_path(status: "needs_human")
        assert_select "[data-testid=needs-human-reason]", count: 1
        assert_select "[data-testid=return-to-queue]", count: 0
      end

      test "a pair an agent holds renders with and without a claimer" do
        @pending.update!(lease_expires_at: 1.hour.from_now, claimed_by: @admin)
        sign_in_as(@admin, stub_auth: true)

        get admin_books_duplicate_candidates_path
        assert_response :success
        assert_select "[data-testid=agent-holding]", text: /#{Regexp.escape(@admin.email)}/

        @pending.update!(claimed_by: nil)
        get admin_books_duplicate_candidates_path
        assert_response :success
        assert_select "[data-testid=agent-holding]", count: 1
        assert_select "[data-testid=agent-holding]", text: /#{Regexp.escape(@admin.email)}/, count: 0
      end

      test "an ordinary pending pair has no waiting or holding notice" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_duplicate_candidates_path

        assert_select "[data-testid=agent-holding]", count: 0
        assert_select "[data-testid=needs-human-reason]", count: 0
        assert_select "[data-testid=return-to-queue]", count: 0
      end

      test "return_to_queue puts a waiting pair back and returns to the URL the form named" do
        hand_to_a_person(@pending)
        sign_in_as(@admin, stub_auth: true)

        post return_to_queue_admin_books_duplicate_candidate_path(@pending),
          params: {return_to: admin_books_duplicate_candidates_path(status: "needs_human", page: 1)}

        assert_redirected_to admin_books_duplicate_candidates_path(status: "needs_human", page: 1)
        assert_nil @pending.reload.needs_human_at
        assert flash[:alert].blank?
      end

      test "return_to_queue ignores a return_to that is not this index" do
        hand_to_a_person(@pending)
        sign_in_as(@admin, stub_auth: true)

        post return_to_queue_admin_books_duplicate_candidate_path(@pending), params: {return_to: "https://evil.example/admin/duplicate_candidates"}

        assert_redirected_to admin_books_duplicate_candidates_path
      end

      test "return_to_queue on a pair that is not waiting alerts and changes nothing" do
        sign_in_as(@admin, stub_auth: true)

        assert_no_changes -> { @pending.reload.attributes } do
          post return_to_queue_admin_books_duplicate_candidate_path(@pending), params: {return_to: admin_books_duplicate_candidates_path}
        end

        assert_redirected_to admin_books_duplicate_candidates_path
        assert flash[:alert].present?
      end

      test "a books viewer cannot return a pair to the queue" do
        hand_to_a_person(@pending)
        sign_in_as(@viewer, stub_auth: true)

        post return_to_queue_admin_books_duplicate_candidate_path(@pending)

        assert_redirected_to books_root_path
        assert_not_nil @pending.reload.needs_human_at
      end

      test "return_to_queue of another domain's pair 404s" do
        sign_in_as(@admin, stub_auth: true)
        post return_to_queue_admin_books_duplicate_candidate_path(@games_pair)
        assert_response :not_found
      end

      test "index loads the claimers of held pairs in one query, not one per pair" do
        sign_in_as(@admin, stub_auth: true)
        user_queries = lambda do
          count = 0
          counter = ->(*, payload) { count += 1 if payload[:sql].include?('FROM "users"') }
          ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get admin_books_duplicate_candidates_path }
          count
        end
        baseline = user_queries.call

        now = Time.current
        DuplicateCandidate.insert_all((1..5).map { |i|
          {item_type: "Books::Book", item_a_id: 900_000_000 + i, item_b_id: 950_000_000 + i, source: 4, status: 0, evidence: {},
           lease_expires_at: 1.hour.from_now, claimed_by_id: @admin.id, created_at: now, updated_at: now}
        })

        assert_operator user_queries.call, :<=, baseline + 1
      end

      # ---- merge ----------------------------------------------------------------

      def post_merge(pair, source:, target:, confirm: "1", return_to: admin_books_duplicate_candidates_path(page: 1))
        post merge_admin_books_duplicate_candidate_path(pair),
          params: {source_id: source.id, target_id: target.id, confirm_merge: confirm, return_to: return_to}.compact
      end

      test "merge A into B deletes A, marks the pair merged and returns to the page it came from" do
        GenerateUserFavoritesListsJob.stubs(:perform_async)
        sign_in_as(@admin, stub_auth: true)
        a, b = [@got, @clash].sort_by(&:id)

        post_merge(@pending, source: a, target: b)

        assert_redirected_to admin_books_duplicate_candidates_path(page: 1)
        assert_match "Successfully merged", flash[:notice]
        assert_not ::Books::Book.exists?(a.id)
        assert ::Books::Book.exists?(b.id)
        assert @pending.reload.merged?
        assert_equal @admin, @pending.resolved_by
        assert @pending.resolved_via_admin_ui?
      end

      test "merge B into A deletes B" do
        GenerateUserFavoritesListsJob.stubs(:perform_async)
        sign_in_as(@admin, stub_auth: true)
        a, b = [@got, @clash].sort_by(&:id)

        post_merge(@pending, source: b, target: a)

        assert_not ::Books::Book.exists?(b.id)
        assert ::Books::Book.exists?(a.id)
      end

      # The delete gate execute_action enforces for a destructive action; a
      # merge here must not be a way around it.
      test "a books domain editor cannot merge" do
        GenerateUserFavoritesListsJob.stubs(:perform_async)
        editor = users(:regular_user)
        editor.domain_roles.create!(domain: :books, permission_level: :editor)
        sign_in_as(editor, stub_auth: true)

        post_merge(@pending, source: @got, target: @clash)

        assert_match "not authorized", flash[:alert]
        assert ::Books::Book.exists?(@got.id), "an editor must not be able to delete via merge"
        assert @pending.reload.pending?
      end

      test "a viewer cannot merge" do
        sign_in_as(@viewer, stub_auth: true)
        post_merge(@pending, source: @got, target: @clash)

        assert_redirected_to books_root_path
        assert ::Books::Book.exists?(@got.id)
      end

      test "merge of a resolved pair merges nothing" do
        sign_in_as(@admin, stub_auth: true)
        @pending.update!(status: :not_duplicate)

        post_merge(@pending, source: @got, target: @clash)

        assert_redirected_to admin_books_duplicate_candidates_path(page: 1)
        assert_match "already", flash[:alert]
        assert ::Books::Book.exists?(@got.id)
        assert ::Books::Book.exists?(@clash.id)
      end

      # A merge elsewhere re-keys pending pairs onto its survivor in place, so
      # by the time a form posts, its pair can name a record it never showed.
      test "merge refuses when the pair no longer names the records the form showed" do
        sign_in_as(@admin, stub_auth: true)
        other = books_books(:war_and_peace)
        a, b = [@clash.id, other.id].minmax
        @pending.update!(item_a_id: a, item_b_id: b)

        post_merge(@pending, source: @got, target: @clash)

        assert_redirected_to admin_books_duplicate_candidates_path(page: 1)
        assert_match "changed", flash[:alert]
        assert ::Books::Book.exists?(@got.id)
        assert ::Books::Book.exists?(other.id)
        assert ::Books::Book.exists?(@clash.id)
      end

      test "merge refuses when one of the records no longer exists" do
        sign_in_as(@admin, stub_auth: true)
        ghost = DuplicateCandidate.create!(item_type: "Books::Book", item_a_id: @got.id, item_b_id: 999_999_999, source: :ai, status: :pending, evidence: {})

        post merge_admin_books_duplicate_candidate_path(ghost), params: {source_id: 999_999_999, target_id: @got.id, confirm_merge: "1"}

        assert_redirected_to admin_books_duplicate_candidates_path
        assert_match "no longer exists", flash[:alert]
        assert ghost.reload.pending?
      end

      test "merge without the confirm box reports the action's error and merges nothing" do
        sign_in_as(@admin, stub_auth: true)

        post_merge(@pending, source: @got, target: @clash, confirm: nil)

        assert_match "confirm", flash[:alert]
        assert ::Books::Book.exists?(@got.id)
        assert @pending.reload.pending?
      end

      test "merge ignores a return_to that is not this index" do
        sign_in_as(@admin, stub_auth: true)
        @pending.update!(status: :not_duplicate)

        post_merge(@pending, source: @got, target: @clash, return_to: "https://evil.example/admin/duplicate_candidates")
        assert_redirected_to admin_books_duplicate_candidates_path(status: "not_duplicate")

        post_merge(@pending, source: @got, target: @clash, return_to: admin_books_books_path)
        assert_redirected_to admin_books_duplicate_candidates_path(status: "not_duplicate")
      end

      test "merge of another domain's pair 404s" do
        sign_in_as(@admin, stub_auth: true)
        post merge_admin_books_duplicate_candidate_path(@games_pair), params: {source_id: 1, target_id: 2, confirm_merge: "1"}
        assert_response :not_found
      end

      test "a dismissed pair offers no actions" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_duplicate_candidates_path(status: "not_duplicate")

        assert_select "[data-testid=pair-actions]", count: 0
        assert_select "form[data-testid=merge-form]", count: 0
      end

      test "a viewer sees pairs but no actions and cannot dismiss" do
        sign_in_as(@viewer, stub_auth: true)
        get admin_books_duplicate_candidates_path
        assert_response :success
        assert_select "[data-testid=pair-actions]", count: 0

        post dismiss_admin_books_duplicate_candidate_path(@pending), params: {resolution_note: "nope"}
        assert_redirected_to books_root_path
        assert @pending.reload.pending?
      end

      test "a pair whose record no longer exists says so and offers dismissal only" do
        sign_in_as(@admin, stub_auth: true)
        ghost = DuplicateCandidate.create!(item_type: "Books::Book", item_a_id: @got.id, item_b_id: 999_999_999, source: :ai, status: :pending, evidence: {})

        get admin_books_duplicate_candidates_path

        assert_select "[data-testid=pair-row][data-pair-id=?]", ghost.id.to_s do
          assert_select "[data-testid=pair-side][data-record-id='999999999'][data-missing=true]"
          assert_select "form[data-testid=dismiss-form]"
          assert_select "form[data-testid=merge-form]", count: 0
        end
      end

      test "dismiss marks the pair not a duplicate with the note and resolver" do
        sign_in_as(@admin, stub_auth: true)
        post dismiss_admin_books_duplicate_candidate_path(@pending), params: {resolution_note: "Different novels."}

        assert_redirected_to admin_books_duplicate_candidates_path
        @pending.reload
        assert @pending.not_duplicate?
        assert_equal @admin, @pending.resolved_by
        assert @pending.resolved_via_admin_ui?
        assert_equal "Different novels.", @pending.resolution_note
        assert_not_nil @pending.resolved_at
      end

      test "dismiss returns to the page it came from" do
        sign_in_as(@admin, stub_auth: true)
        post dismiss_admin_books_duplicate_candidate_path(@pending), params: {return_to: admin_books_duplicate_candidates_path(page: 2)}

        assert_redirected_to admin_books_duplicate_candidates_path(page: 2)
        assert @pending.reload.not_duplicate?
      end

      test "dismiss of a resolved pair changes nothing" do
        sign_in_as(@admin, stub_auth: true)
        before = [@dismissed.status, @dismissed.resolution_note, @dismissed.resolved_at]

        post dismiss_admin_books_duplicate_candidate_path(@dismissed), params: {resolution_note: "again"}

        assert_redirected_to admin_books_duplicate_candidates_path(status: "not_duplicate")
        assert_equal before, [@dismissed.reload.status, @dismissed.resolution_note, @dismissed.resolved_at]
      end

      test "dismiss of another domain's pair 404s" do
        sign_in_as(@admin, stub_auth: true)
        post dismiss_admin_books_duplicate_candidate_path(@games_pair)
        assert_response :not_found
      end

      test "a dismissed pair is never re-raised by the finder's never-merge check" do
        sign_in_as(@admin, stub_auth: true)
        post dismiss_admin_books_duplicate_candidate_path(@pending)

        assert DuplicateCandidate.not_duplicate?(item_type: "Books::Book", ids: [@clash.id, @got.id])
      end
    end
  end
end
