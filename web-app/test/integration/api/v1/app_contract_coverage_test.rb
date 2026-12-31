require "test_helper"

module Api
  module V1
    # The app document's twin of ContractCoverageTest: every documented response
    # of config/api/v1/app_openapi.yaml must be reachable and conform. The app's
    # clients are generated from that file, so the problem codes and the null
    # fields it allows are exercised too, below the map.
    class AppContractCoverageTest < ActionDispatch::IntegrationTest
      EXERCISES = {
        ["GET", "/api/v1/app/openapi.json", "200"] => -> { get "/api/v1/app/openapi.json" },
        ["GET", "/api/v1/app/openapi.json", "429"] => -> { with_ip_limit_of_zero(:unauthenticated) { get "/api/v1/app/openapi.json" } },
        ["POST", "/api/v1/app/guest", "201"] => -> { post_guest },
        ["POST", "/api/v1/app/guest", "401"] => -> { post_guest(headers: {}) },
        ["POST", "/api/v1/app/guest", "429"] => -> { with_ip_limit_of_zero(:app_guest_pass) { post_guest } },
        ["POST", "/api/v1/app/guest", "503"] => -> { without_app_check_keys { post_guest } },
        ["POST", "/api/v1/app/session", "201"] => -> { sign_in_to_app },
        ["POST", "/api/v1/app/session", "400"] => -> { sign_in_to_app(token: nil) },
        ["POST", "/api/v1/app/session", "401"] => -> { with_sign_in_error(:invalid_token) { sign_in_to_app } },
        ["POST", "/api/v1/app/session", "403"] => -> { with_sign_in_error(:email_verification_required) { sign_in_to_app } },
        ["POST", "/api/v1/app/session", "409"] => -> { with_sign_in_error(:ambiguous_account) { sign_in_to_app } },
        ["POST", "/api/v1/app/session", "422"] => -> { with_sign_in_error(:unsupported_provider) { sign_in_to_app } },
        ["POST", "/api/v1/app/session", "429"] => -> { with_ip_limit_of_zero(:app_session) { sign_in_to_app } },
        ["POST", "/api/v1/app/session", "503"] => -> { with_sign_in_error(:account_lookup_failed) { sign_in_to_app } },
        ["DELETE", "/api/v1/app/session", "204"] => -> { delete "/api/v1/app/session", headers: reader_headers },
        ["DELETE", "/api/v1/app/session", "401"] => -> { delete "/api/v1/app/session" },
        ["DELETE", "/api/v1/app/session", "429"] => -> { with_ip_limit_of_zero(:app_guest_address) { delete "/api/v1/app/session", headers: AppCheckTokenHelper.header } },
        ["DELETE", "/api/v1/app/session", "503"] => -> { without_app_check_keys { delete "/api/v1/app/session", headers: reader_headers } },
        ["POST", "/api/v1/app/sign_in_hint", "200"] => -> { post_hint(users(:google_user).email) },
        ["POST", "/api/v1/app/sign_in_hint", "400"] => -> { post_hint("") },
        ["POST", "/api/v1/app/sign_in_hint", "401"] => -> { post_hint("a@example.com", headers: {}) },
        ["POST", "/api/v1/app/sign_in_hint", "429"] => -> { with_ip_limit_of_zero(:app_sign_in_hint) { post_hint("a@example.com") } },
        ["POST", "/api/v1/app/sign_in_hint", "503"] => -> { without_app_check_keys { post_hint("a@example.com") } },
        ["GET", "/api/v1/app/me", "200"] => -> { get_me },
        ["GET", "/api/v1/app/me", "401"] => -> { get_me(headers: AppCheckTokenHelper.guest_headers) },
        ["GET", "/api/v1/app/me", "403"] => -> { get_me(headers: bearer(ApiTokenSecrets::MEMBER)) },
        ["GET", "/api/v1/app/me", "429"] => -> { with_exhausted_limit { get_me } },
        ["GET", "/api/v1/app/me", "503"] => -> { without_app_check_keys { get_me } }
      }.freeze

      setup do
        host! Rails.application.config.domains[:books].to_s.split(",").first
        ::Services::Api::AppCheck.reset_key_cache!
        AppCheckTokenHelper.configure!
        FirebaseTokenHelper.stub_certs
      end

      teardown { ::Services::Api::AppCheck.reset_key_cache! }

      test "the map and the document describe the same responses" do
        documented = OpenapiFirst::Test[:app].routes.to_a.flat_map do |route|
          route.responses.to_a.map { |resp| [route.request_method, route.path, resp.status.to_s] }
        end.uniq

        assert_equal documented.sort, EXERCISES.keys.sort,
          "documented responses and EXERCISES disagree -- add the missing entry to whichever side lacks it"
      end

      EXERCISES.each do |(method, path, status), exercise|
        test "#{method} #{path} answers a conforming #{status}" do
          instance_exec(&exercise)

          assert_app_conform(Integer(status))
        end
      end

      # --- what one entry per status cannot show ---------------------------------

      test "every sign-in failure conforms" do
        App::SessionsController::PROBLEMS.each do |error_code, problem|
          with_sign_in_error(error_code) { sign_in_to_app }

          assert_app_conform(::Api::Problem.new(problem).status, code: problem)
        end
      end

      test "App Check refusing or unable to verify a sign-in conforms" do
        sign_in_to_app(headers: {})
        assert_app_conform(401, code: :app_check_failed)

        without_app_check_keys { sign_in_to_app }
        assert_app_conform(503, code: :service_unavailable)
      end

      test "App Check refusals over the failure window conform on every credential endpoint" do
        requests = [-> { post_guest(headers: {}) }, -> { sign_in_to_app(headers: {}) },
          -> { delete "/api/v1/app/session" }, -> { post_hint("a@example.com", headers: {}) }]

        requests.each do |request|
          with_ip_limit_of_zero(:unauthenticated) { instance_exec(&request) }

          assert_app_conform(429, code: :rate_limited)
        end
      end

      test "every way me refuses a caller conforms" do
        app_check = AppCheckTokenHelper.header

        {
          {} => [401, :unauthenticated],
          app_check => [401, :unauthenticated],
          reader_headers.except("X-Firebase-AppCheck") => [401, :app_check_failed],
          app_check.merge(bearer("tga_#{"x" * 40}")) => [401, :invalid_token],
          AppCheckTokenHelper.guest_headers => [401, :sign_in_required],
          bearer(ApiTokenSecrets::MEMBER) => [403, :forbidden],
          bearer(ApiTokenSecrets::MUSIC_ONLY) => [403, :insufficient_scope],
          bearer(ApiTokenSecrets::NON_MEMBER) => [403, :membership_required]
        }.each do |headers, (status, code)|
          get_me(headers: headers)

          assert_app_conform(status, code: code)
        end
      end

      test "me over an address window, which has no daily one, conforms" do
        with_ip_limit_of_zero(:app_guest_address) { get_me(headers: AppCheckTokenHelper.guest_headers) }

        assert_app_conform(429, code: :rate_limited)
        assert_nil response.headers["X-RateLimit-Daily-Limit"]
      end

      test "an account with no name, email or provider conforms" do
        users(:google_user).update_columns(name: nil, email: nil, external_provider: nil)

        get_me

        assert_app_conform(200)
        assert_equal [nil, nil, nil], response.parsed_body["data"].values_at("name", "email", "provider")
      end

      test "a sign-in hint for an unknown address conforms" do
        post_hint("no-such-account@example.com")

        assert_app_conform(200)
        assert_equal({"data" => nil}, response.parsed_body)
      end

      test "the document lists exactly the providers an account and a hint can name" do
        schemas = ::Api::OpenapiDocument.raw(:app).dig("components", "schemas")

        assert_equal (User.external_providers.keys + [nil]).to_set,
          schemas.dig("AppUser", "properties", "provider", "enum").to_set
        assert_equal ::Services::AuthProviderRegistry.all.keys.to_set,
          schemas.dig("SignInHintItem", "properties", "data", "properties", "provider", "enum").to_set
      end

      private

      def assert_app_conform(status, code: nil)
        assert_api_response_conform(status: status, api: :app)
        assert_equal code.to_s, response.parsed_body["code"] if code
      end

      def reader_headers = AppCheckTokenHelper.reader_headers(users(:google_user))

      def post_guest(headers: AppCheckTokenHelper.header) = post("/api/v1/app/guest", headers: headers)

      def post_hint(email, headers: AppCheckTokenHelper.header)
        post "/api/v1/app/sign_in_hint", params: {email: email}, headers: headers, as: :json
      end

      def get_me(headers: reader_headers) = get("/api/v1/app/me", headers: headers)

      def sign_in_to_app(token: firebase_token, headers: AppCheckTokenHelper.header)
        post "/api/v1/app/session", params: {firebase_id_token: token}, headers: headers, as: :json
      end

      # A real Firebase ID token for the google_user fixture.
      def firebase_token
        user = users(:google_user)
        FirebaseTokenHelper.token({
          "sub" => user.auth_uid,
          "email" => user.email,
          "name" => user.name,
          "firebase" => {"sign_in_provider" => "google.com", "identities" => {"google.com" => ["1234"]}}
        })
      end

      def with_sign_in_error(error_code)
        ::Services::AuthenticationService.stubs(:call).returns({success: false, error: "Why it failed", error_code: error_code})
        yield
      ensure
        ::Services::AuthenticationService.unstub(:call)
      end

      # The first request from any address is already over the limit, so the real
      # limiter writes the headers.
      def with_ip_limit_of_zero(window)
        limit = ::Services::Api::RateLimiter::IP_WINDOWS.fetch(window)
        Rails.application.config.x.api.stubs(limit).returns(0)
        yield
      ensure
        Rails.application.config.x.api.unstub(limit)
      end

      def without_app_check_keys
        ::Services::Api::AppCheck.reset_key_cache!
        AppCheckTokenHelper.stub_key_fetch_failure!
        yield
      end
    end
  end
end
