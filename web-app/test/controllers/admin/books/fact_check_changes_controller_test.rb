require "test_helper"

module Admin
  module Books
    class FactCheckChangesControllerTest < ActionDispatch::IntegrationTest
      include SqlCapture

      setup do
        host! Rails.application.config.domains[:books]
        @admin = users(:admin_user)
        @viewer = users(:books_viewer_user)
        @book = ::Books::Book.create!(title: "Changes Controller Book", first_published_year: 1967)
        @written = row("first_published_year" => {"old" => 1971, "value" => 1967, "applied" => true, "reason" => "corrected", "sources" => []})
        @held = row("subtitle" => {"old" => "a", "value" => "b", "applied" => false, "reason" => "held", "sources" => []})
      end

      def row(facts)
        @book.enrichments.create!(kind: "books.fact_check", mode: :agent, provider: "agent", outcome: :applied, recognized: true, facts: facts)
      end

      test "index lists written lines by default" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_fact_check_changes_path
        assert_response :success
        assert_select "[data-testid=?]", "change-#{@written.id}-first_published_year"
        assert_select "[data-testid=?]", "change-#{@held.id}-subtitle", count: 0
      end

      test "the held filter lists held lines without a revert button" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_fact_check_changes_path(filter: "held")
        assert_response :success
        assert_select "[data-testid=?]", "change-#{@held.id}-subtitle"
        assert_select "[data-testid^=revert-]", count: 0
      end

      test "the queue page links to Changes for fact check only" do
        sign_in_as(@admin, stub_auth: true)
        get admin_books_enrichment_queue_path("fact_check")
        assert_select "[data-testid=changes-link]"
        get admin_books_enrichment_queue_path("origin")
        assert_select "[data-testid=changes-link]", count: 0
      end

      test "a writer reverts a line and is sent back to the index" do
        sign_in_as(@admin, stub_auth: true)
        post revert_admin_books_fact_check_change_path(@written, field: "first_published_year")
        assert_redirected_to admin_books_fact_check_changes_path(filter: "written")
        assert_equal 1971, @book.reload.first_published_year
      end

      test "a refused revert redirects with an alert and changes nothing" do
        @book.update!(first_published_year: 2000)
        sign_in_as(@admin, stub_auth: true)
        post revert_admin_books_fact_check_change_path(@written, field: "first_published_year")
        assert_response :redirect
        assert flash[:alert].present?
        assert_equal 2000, @book.reload.first_published_year
      end

      test "a read-only books user cannot revert" do
        sign_in_as(@viewer, stub_auth: true)
        post revert_admin_books_fact_check_change_path(@written, field: "first_published_year")
        assert_redirected_to books_root_path
        assert_equal 1967, @book.reload.first_published_year
      end

      test "the page's query count does not grow with the number of lines" do
        sign_in_as(@admin, stub_auth: true)
        add = lambda do
          book = ::Books::Book.create!(title: "Another #{SecureRandom.hex(3)}", first_published_year: 1967)
          request = ::EnrichmentRequest.create!(enrichable: book, kind: "books.fact_check", reason: "missing", status: :done)
          book.enrichments.create!(kind: "books.fact_check", mode: :agent, provider: "agent", outcome: :applied, recognized: true,
            facts: {"first_published_year" => {"old" => 1, "value" => 2, "applied" => true, "reason" => "corrected", "sources" => []},
                    "queue_request_id" => {"value" => request.id, "applied" => false, "reason" => "input"}})
        end
        add.call
        get admin_books_fact_check_changes_path
        few = capture_sql { get admin_books_fact_check_changes_path }.size
        4.times { add.call }
        many = capture_sql { get admin_books_fact_check_changes_path }.size
        assert_equal few, many
      end
    end
  end
end
