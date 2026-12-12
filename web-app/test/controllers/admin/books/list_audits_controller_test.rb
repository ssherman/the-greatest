require "test_helper"

module Admin
  module Books
    class ListAuditsControllerTest < ActionDispatch::IntegrationTest
      setup do
        @admin_user = users(:admin_user)
        @regular_user = users(:regular_user)
        @viewer = users(:books_viewer_user)
        @list = lists(:books_list)
        host! Rails.application.config.domains[:books]
      end

      def open_audit_for(user)
        ListAudit.create!(list: @list, user: user, status: :in_progress,
          started_at: Time.current, lease_expires_at: 1.hour.from_now)
      end

      def books_audit_ids
        ListAudit.joins(:list).where(lists: {type: "Books::List"}).pluck(:id)
      end

      def finished_audits(count, started_at:)
        count.times.map do
          ListAudit.create!(list: @list, user: @regular_user, status: :finished, verdict: :verified,
            started_at: started_at, finished_at: started_at + 1.minute)
        end
      end

      test "index pages every audit exactly once" do
        # One shared started_at, so the order across the page boundary rests on the id tiebreak.
        finished_audits(55, started_at: 1.hour.ago)
        # The newest audit of all, on a music list: it would lead page 1 if the scope leaked.
        ListAudit.create!(list: lists(:music_albums_list), status: :finished, verdict: :verified,
          started_at: 1.minute.ago, finished_at: Time.current)
        sign_in_as(@admin_user, stub_auth: true)

        get admin_books_list_audits_path
        first = @controller.view_assigns["audits"].map(&:id)
        pagy = @controller.view_assigns["pagy"]
        get admin_books_list_audits_path(page: 2)
        second = @controller.view_assigns["audits"].map(&:id)

        assert_equal [50, 6, 56, 2], [first.size, second.size, pagy.count, pagy.pages]
        assert_empty first & second
        assert_equal books_audit_ids.sort, (first + second).sort
        assert_equal list_audits(:books_verified_audit).id, second.last
        assert_equal first.sort.reverse, first
      end

      test "index past the last page renders an empty page" do
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_list_audits_path(page: 999)
        assert_response :success
        assert_empty @controller.view_assigns["audits"]
      end

      test "index treats a junk page as page 1" do
        sign_in_as(@admin_user, stub_auth: true)
        ["abc", "0"].each do |junk|
          get admin_books_list_audits_path(page: junk)
          assert_response :success
          assert_equal 1, @controller.view_assigns["pagy"].page
        end
      end

      test "index redirects a regular user" do
        sign_in_as(@regular_user, stub_auth: true)
        get admin_books_list_audits_path
        assert_redirected_to books_root_path
      end

      test "index allows an admin and assigns the prompt and counts" do
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_list_audits_path
        assert_response :success
        assert_equal ::Services::AgentPrompts.for_list_audit, @controller.view_assigns["agent_prompt"]
        assert_equal ::Services::Lists::Audits::Counts.call, @controller.view_assigns["counts"]
      end

      test "index allows a books viewer" do
        sign_in_as(@viewer, stub_auth: true)
        get admin_books_list_audits_path
        assert_response :success
      end

      test "index renders with an in-progress and a released audit" do
        open_audit_for(@regular_user)
        other = ::Books::List.create!(name: "Other", status: :approved)
        ListAudit.create!(list: other, user: @regular_user, status: :released,
          started_at: 2.hours.ago, finished_at: 1.hour.ago, lease_expires_at: 1.hour.from_now)
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_list_audits_path
        assert_response :success
      end

      test "release by an admin releases another user's audit" do
        audit = open_audit_for(@regular_user)
        sign_in_as(@admin_user, stub_auth: true)
        post release_admin_books_list_audit_path(audit)
        assert_redirected_to admin_books_list_audits_path
        assert audit.reload.released?
      end

      test "release returns to the page it was made from" do
        audit = open_audit_for(@regular_user)
        sign_in_as(@admin_user, stub_auth: true)
        post release_admin_books_list_audit_path(audit),
          headers: {"HTTP_REFERER" => admin_books_list_audits_url(page: 2)}
        assert_redirected_to admin_books_list_audits_url(page: 2)
      end

      test "a viewer cannot release" do
        audit = open_audit_for(@regular_user)
        sign_in_as(@viewer, stub_auth: true)
        post release_admin_books_list_audit_path(audit)
        assert_redirected_to books_root_path
        assert audit.reload.in_progress?
      end

      test "releasing an audit that is no longer open redirects with an alert" do
        audit = ListAudit.find_by!(list: @list)
        sign_in_as(@admin_user, stub_auth: true)
        post release_admin_books_list_audit_path(audit)
        assert_redirected_to admin_books_list_audits_path
        assert audit.reload.finished?
      end
    end
  end
end
