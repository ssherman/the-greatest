require "test_helper"

module Api
  class ProblemTest < ActiveSupport::TestCase
    setup { Current.domain = :books }

    test "every code has a status and a title" do
      Problem::CODES.each do |code|
        problem = Problem.new(code)
        assert_kind_of Integer, problem.status
        assert problem.title.present?, "#{code} has no title"
      end
    end

    test "the statuses match RFC 6750 and the spec" do
      assert_equal 401, Problem.new(:unauthenticated).status
      assert_equal 401, Problem.new(:invalid_token).status
      assert_equal 403, Problem.new(:membership_required).status
      assert_equal 403, Problem.new(:insufficient_scope).status
      assert_equal 404, Problem.new(:not_found).status
      assert_equal 400, Problem.new(:invalid_parameter).status
      assert_equal 429, Problem.new(:rate_limited).status
    end

    test "to_h is an RFC 9457 body with a stable code and a type on this host's docs page" do
      body = Problem.new(:rate_limited, detail: "Slow down.").to_h

      assert_equal "https://dev-new.thegreatestbooks.org/developers#errors-rate_limited", body[:type]
      assert_equal "Rate limit exceeded", body[:title]
      assert_equal 429, body[:status]
      assert_equal "rate_limited", body[:code]
      assert_equal "Slow down.", body[:detail]
    end

    test "detail is omitted, not null, when absent" do
      refute Problem.new(:not_found).to_h.key?(:detail)
    end

    test "an unknown code raises at construction" do
      assert_raises(KeyError) { Problem.new(:teapot) }
    end

    test "the public code list is unchanged" do
      assert_equal %i[unauthenticated invalid_token membership_required insufficient_scope forbidden not_found
        invalid_parameter conflict unprocessable rate_limited search_unavailable bad_gateway service_unavailable],
        Problem::CODES
    end

    test "every app code has its status and title" do
      expected = {
        app_check_failed: [401, "App verification failed"],
        sign_in_required: [401, "Sign in required"],
        invalid_firebase_token: [401, "Invalid sign-in token"],
        email_verification_required: [403, "Email verification required"],
        ambiguous_account: [409, "Ambiguous account"],
        unsupported_provider: [422, "Unsupported sign-in method"],
        account_lookup_failed: [503, "Account lookup failed"],
        user_creation_failed: [503, "Account creation failed"],
        authentication_failed: [503, "Sign-in failed"]
      }

      actual = Problem::APP_CODES.to_h do |code|
        problem = Problem.new(code)
        [code, [problem.status, problem.title]]
      end

      assert_equal expected, actual
    end

    test "an app code points at the app document" do
      body = Problem.new(:sign_in_required, detail: "Sign in to use your library.").to_h

      assert_equal "https://dev-new.thegreatestbooks.org/api/v1/app/openapi.json", body[:type]
      assert_equal "Sign in required", body[:title]
      assert_equal 401, body[:status]
      assert_equal "sign_in_required", body[:code]
      assert_equal "Sign in to use your library.", body[:detail]
    end

    test "no code is in both lists" do
      assert_empty Problem::CODES & Problem::APP_CODES
    end
  end
end
