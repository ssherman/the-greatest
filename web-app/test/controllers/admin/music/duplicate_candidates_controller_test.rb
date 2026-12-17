require "test_helper"

module Admin
  module Music
    class DuplicateCandidatesControllerTest < ActionDispatch::IntegrationTest
      setup do
        host! Rails.application.config.domains[:music]
        sign_in_as(users(:admin_user), stub_auth: true)
      end

      test "index renders empty for music" do
        get admin_duplicate_candidates_path

        assert_response :success
        assert_select "[data-testid=pair-row]", count: 0
      end

      test "there is no Needs a person tab or return route, and needs_human falls back to pending" do
        get admin_duplicate_candidates_path(status: "needs_human")

        assert_response :success
        assert_select "[data-testid=status-tab-needs_human]", count: 0
        assert_select "[data-testid^=status-tab-pending].tab-active", count: 1
        assert_not Rails.application.routes.named_routes.key?(:return_to_queue_admin_duplicate_candidate)
      end
    end
  end
end
