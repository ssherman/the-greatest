require "test_helper"

module Admin
  module Books
    class WorkflowsControllerTest < ActionDispatch::IntegrationTest
      setup do
        @admin_user = users(:admin_user)
        @regular_user = users(:regular_user)
        @book = books_books(:war_and_peace)
        @author = books_authors(:tolstoy)
        host! Rails.application.config.domains[:books]
      end

      def make_run(workflow: "books.book_enrichment", enrichable: @book, status: :completed, initiated_by: "test", steps: {}, **attrs)
        run = WorkflowRun.create!(workflow: workflow, definition_version: 1, enrichable: enrichable,
          initiated_by: initiated_by, status: status, **attrs)
        steps.each do |key, state|
          run.steps.create!(key: key.to_s, queue: "default", lease_seconds: 60, state: state, **((state.to_s == "waiting") ? {run_after: 1.hour.from_now} : {}))
        end
        run
      end

      def run_ids_on_page
        css_select("[data-testid='run-row']").map { |row| row["data-run-id"].to_i }
      end

      test "index renders for an admin" do
        WorkflowRun.destroy_all
        run = make_run(steps: {a: :succeeded, b: :waiting})
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_workflows_path
        assert_response :success
        assert_includes run_ids_on_page, run.id
        assert_select "[data-testid='summary-row']", minimum: 1
        assert_select "[data-testid='running-row']", count: 0
      end

      test "running now counts steps of running runs, splitting waiting into due and scheduled" do
        WorkflowRun.destroy_all
        make_run(status: :running, steps: {a: :waiting, b: :ready})
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_workflows_path
        assert_response :success
        assert_select "[data-testid='running-row']", count: 1
      end

      test "index renders with no runs at all" do
        WorkflowRun.destroy_all
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_workflows_path
        assert_response :success
        assert_select "[data-testid='no-runs']"
      end

      test "workflow filter narrows the table" do
        book_run = make_run
        author_run = make_run(workflow: "books.author_enrichment", enrichable: @author)
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_workflows_path(workflow: "books.author_enrichment")
        assert_includes run_ids_on_page, author_run.id
        refute_includes run_ids_on_page, book_run.id
      end

      test "status filter narrows the table" do
        done = make_run(status: :completed)
        cancelled = make_run(status: :cancelled)
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_workflows_path(status: "cancelled")
        assert_includes run_ids_on_page, cancelled.id
        refute_includes run_ids_on_page, done.id
      end

      test "initiated_by filter narrows the table" do
        mine = make_run(initiated_by: "backfill-x")
        other = make_run(initiated_by: "someone-else")
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_workflows_path(initiated_by: "backfill-x")
        assert_includes run_ids_on_page, mine.id
        refute_includes run_ids_on_page, other.id
      end

      test "step state filter keeps runs with a step in that state" do
        failing = make_run(steps: {a: :succeeded, b: :failed})
        fine = make_run(steps: {a: :succeeded})
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_workflows_path(step_state: "failed")
        assert_includes run_ids_on_page, failing.id
        refute_includes run_ids_on_page, fine.id
      end

      test "an unknown filter value is ignored rather than raising" do
        run = make_run
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_workflows_path(status: "bogus", step_state: "bogus")
        assert_response :success
        assert_includes run_ids_on_page, run.id
      end

      test "paginates at 50 and keeps filters in the page links" do
        55.times { make_run(initiated_by: "bulk") }
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_workflows_path(initiated_by: "bulk")
        assert_equal 50, run_ids_on_page.size
        get admin_books_workflows_path(initiated_by: "bulk", page: 2)
        assert_equal 5, run_ids_on_page.size
        get admin_books_workflows_path(initiated_by: "bulk")
        assert_select "nav a[href*='initiated_by=bulk']"
      end

      test "the table loads steps and targets with one query each, however many runs" do
        12.times { |i| make_run(enrichable: (i.even? ? @book : @author), workflow: "books.w#{i}", steps: {a: :succeeded, b: :failed}) }
        sign_in_as(@admin_user, stub_auth: true)
        sqls = []
        counter = ->(*, payload) { sqls << payload[:sql] unless payload[:name] == "SCHEMA" || payload[:cached] }
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get admin_books_workflows_path }
        assert_response :success
        assert_equal 1, sqls.count { |sql| sql.include?('FROM "books_books"') }
        assert_equal 1, sqls.count { |sql| sql.include?('FROM "books_authors"') }
        assert_equal 1, sqls.count { |sql| sql.include?('"workflow_steps"."workflow_run_id" IN') }
      end

      test "a removed target is labelled instead of raising" do
        run = make_run(enrichable: @book)
        run.update_columns(enrichable_id: 999_999_999)
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_workflows_path
        assert_response :success
        assert_includes response.body, "(removed)"
      end

      test "needs attention lists a failed step and links its run" do
        run = make_run(steps: {a: :failed}, status: :completed_with_failures)
        run.steps.first.update!(finished_at: 1.hour.ago, error: "boom")
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_workflows_path
        assert_select "[data-testid='attention-row'] a[href=?]", admin_books_workflow_path(run)
      end

      test "non-books runs are left out of the index" do
        music = make_run(workflow: "music.thing", enrichable: music_artists(:david_bowie))
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_workflows_path
        refute_includes run_ids_on_page, music.id
      end

      test "show renders a run with its steps" do
        run = make_run(steps: {a: :succeeded, b: :failed}, options: {"x" => 1}, error_summary: "bad")
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_workflow_path(run)
        assert_response :success
        assert_select "table tbody tr", count: 2
      end

      test "show links the parent run" do
        parent = make_run
        child = make_run(parent_run: parent)
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_workflow_path(child)
        assert_select "a[href=?]", admin_books_workflow_path(parent)
      end

      test "show of a non-books run is a 404" do
        music = make_run(workflow: "music.thing", enrichable: music_artists(:david_bowie))
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_workflow_path(music)
        assert_response :not_found
      end

      test "show of a missing run is a 404" do
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_workflow_path(0)
        assert_response :not_found
      end

      test "redirects a regular user" do
        sign_in_as(@regular_user, stub_auth: true)
        get admin_books_workflows_path
        assert_redirected_to books_root_path
      end
    end
  end
end
