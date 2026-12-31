require "test_helper"

module Api
  module V1
    module App
      class SessionsTest < ActionDispatch::IntegrationTest
        setup do
          host! Rails.application.config.domains[:books].to_s.split(",").first
          ::Services::Api::AppCheck.reset_key_cache!
          AppCheckTokenHelper.configure!
          FirebaseTokenHelper.stub_certs
          @reader = users(:google_user)
        end

        teardown { ::Services::Api::AppCheck.reset_key_cache! }

        def code = response.parsed_body["code"]

        # A real Firebase ID token for the google_user fixture, or for whoever
        # the overrides name.
        def firebase_token(overrides = {})
          FirebaseTokenHelper.token({
            "sub" => @reader.auth_uid,
            "email" => @reader.email,
            "name" => @reader.name,
            "firebase" => {"sign_in_provider" => "google.com", "identities" => {"google.com" => ["1234"]}}
          }.merge(overrides))
        end

        def sign_in_to_app(token = firebase_token, headers: AppCheckTokenHelper.header)
          post "/api/v1/app/session", params: {firebase_id_token: token}, headers: headers, as: :json
        end

        def app_token = response.parsed_body.dig("data", "token")

        def app_headers(token) = AppCheckTokenHelper.header.merge(bearer(token))

        # Every info line the block logs.
        def capture_log_lines
          lines = []
          Rails.logger.stubs(:info).with { |message| lines << message.to_s }
          yield
          lines
        end

        # --- signing in --------------------------------------------------------------

        test "a valid Firebase token returns an app token, its expiry and the user, and the token reads their lists" do
          freeze_time do
            sign_in_to_app

            assert_response :created
            assert_includes response.headers["Cache-Control"], "no-store"
            data = response.parsed_body["data"]
            assert_equal %w[expires_at token user], data.keys.sort
            assert_match ::Services::Api::AppSessions::SECRET_FORMAT, data["token"]
            assert_equal 90.days.from_now, Time.iso8601(data["expires_at"])
            assert_equal({"id" => @reader.id, "name" => @reader.reload.name, "email" => @reader.email, "provider" => "google"}, data["user"])

            get "/api/v1/my/lists", headers: app_headers(data["token"])
            assert_response :success
          end
        end

        test "it creates one session row for the verified client, with a digest and never the token" do
          Rails.application.config.x.api.stubs(:app_check_apps).returns({AppCheckTokenHelper.app_id => "android"})
          headers = AppCheckTokenHelper.header.merge("REMOTE_ADDR" => "203.0.113.9", "User-Agent" => "TGB/1.0")

          assert_difference -> { @reader.sessions.count }, 1 do
            post "/api/v1/app/session", params: {firebase_id_token: firebase_token, client: "ios"}, headers: headers, as: :json
          end

          session = @reader.sessions.order(:id).last
          assert_equal ["android", "203.0.113.9", "TGB/1.0"], [session.client, session.ip_address, session.user_agent]
          assert_equal Digest::SHA256.hexdigest(app_token), session.token_digest
          assert_not_includes session.attributes.values, app_token
        end

        test "a first-time Firebase user is created, with the host as signup domain" do
          ::Services::FirebaseAccountLookup.stubs(:call).returns([])

          assert_difference -> { User.count }, 1 do
            sign_in_to_app(firebase_token("sub" => "app-new-uid", "email" => "app.new@example.com", "name" => "App New"))
          end

          assert_response :created
          user = User.find_by!(auth_uid: "app-new-uid")
          assert_equal [user.id, "app.new@example.com"], response.parsed_body["data"]["user"].values_at("id", "email")
          assert_equal host, user.original_signup_domain
        end

        test "each sign-in failure maps to its own problem and leaves no session" do
          expected = {
            invalid_token: ["invalid_firebase_token", 401],
            unsupported_provider: ["unsupported_provider", 422],
            email_verification_required: ["email_verification_required", 403],
            ambiguous_account: ["ambiguous_account", 409],
            account_lookup_failed: ["account_lookup_failed", 503],
            user_creation_failed: ["user_creation_failed", 503],
            authentication_failed: ["authentication_failed", 503],
            something_new: ["authentication_failed", 503]
          }

          assert_no_difference -> { Session.count } do
            expected.each do |error_code, (problem, status)|
              ::Services::AuthenticationService.stubs(:call).returns({success: false, error: "Why it failed", error_code: error_code})

              sign_in_to_app

              assert_equal [problem, status, "Why it failed"], [code, response.status, response.parsed_body["detail"]], error_code
            end
          end
        end

        test "a Firebase token for another project is invalid_firebase_token" do
          sign_in_to_app(firebase_token("aud" => "other-project"))

          assert_response :unauthorized
          assert_equal "invalid_firebase_token", code
        end

        test "a firebase_id_token that is missing, blank or not a string is invalid_parameter" do
          ::Services::AuthenticationService.expects(:call).never

          [{}, {firebase_id_token: nil}, {firebase_id_token: ""}, {firebase_id_token: 7}, {firebase_id_token: ["x"]}, {firebase_id_token: {a: "b"}}].each do |params|
            post "/api/v1/app/session", params: params, headers: AppCheckTokenHelper.header, as: :json

            assert_response :bad_request, params.inspect
            assert_equal "invalid_parameter", code
            assert_includes response.parsed_body["detail"], "firebase_id_token"
          end
        end

        test "without App Check nobody signs in" do
          ::Services::AuthenticationService.expects(:call).never

          sign_in_to_app("anything", headers: {})

          assert_response :unauthorized
          assert_equal "app_check_failed", code
        end

        test "the 31st sign-in in a minute from one address is a 429" do
          bad = firebase_token("aud" => "other-project")

          freeze_time do
            30.times do
              sign_in_to_app(bad)
              assert_response :unauthorized
            end
            sign_in_to_app(bad)

            assert_response :too_many_requests
            assert response.headers["Retry-After"].present?
          end
        end

        # --- signing out -------------------------------------------------------------

        test "DELETE ends the session: the token is then invalid_token" do
          sign_in_to_app
          token = app_token

          assert_difference -> { @reader.sessions.count }, -1 do
            delete "/api/v1/app/session", headers: app_headers(token)
          end
          assert_response :no_content
          assert_empty response.body

          get "/api/v1/my/lists", headers: app_headers(token)
          assert_response :unauthorized
          assert_equal "invalid_token", code
        end

        test "DELETE with an expired token is a 204 and removes the row" do
          sign_in_to_app
          token = app_token
          session = @reader.sessions.order(:id).last
          session.update_columns(last_active_at: 91.days.ago)

          delete "/api/v1/app/session", headers: app_headers(token)

          assert_response :no_content
          refute Session.exists?(session.id)
        end

        test "DELETE with a dead token, a malformed one, a guest pass, another scheme or no bearer is a 204" do
          authorizations = ["Bearer tga_#{"x" * 40}", "Bearer junk", "Bearer", "Basic dXNlcjpwYXNz",
            "Bearer #{::Services::Api::GuestPasses.issue[:token]}", nil]

          assert_no_difference -> { Session.count } do
            authorizations.each do |authorization|
              headers = AppCheckTokenHelper.header.merge({"Authorization" => authorization}.compact)
              delete "/api/v1/app/session", headers: headers
              assert_response :no_content, authorization.inspect
            end
          end
        end

        test "a DELETE that finds no session counts on the guest address window, and one that ends a session does not" do
          sign_in_to_app
          token = app_token
          remaining = -> { ::Services::Api::RateLimiter.peek_ip(:app_guest_address, "127.0.0.1").minute.remaining }

          freeze_time do
            delete "/api/v1/app/session", headers: app_headers(token)
            assert_response :no_content
            assert_equal 6_000, remaining.call

            delete "/api/v1/app/session", headers: app_headers(token)
            assert_response :no_content
            assert_equal 5_999, remaining.call
            assert_nil response.headers["X-RateLimit-Limit"]
          end
        end

        test "over the guest address ceiling a DELETE that finds no session is a 429, and a real sign-out still works" do
          sign_in_to_app
          token = app_token
          Rails.application.config.x.api.stubs(:app_guest_address_per_minute).returns(1)

          freeze_time do
            statuses = Array.new(2) do
              delete "/api/v1/app/session", headers: app_headers("tga_#{"x" * 40}")
              response.status
            end
            assert_equal [204, 429], statuses
            assert_equal "rate_limited", code
            assert response.headers["Retry-After"].present?

            assert_difference -> { @reader.sessions.count }, -1 do
              delete "/api/v1/app/session", headers: app_headers(token)
            end
            assert_response :no_content
          end
        end

        test "DELETE without App Check is app_check_failed and ends nothing" do
          sign_in_to_app
          token = app_token

          assert_no_difference -> { Session.count } do
            delete "/api/v1/app/session", headers: bearer(token)
          end

          assert_response :unauthorized
          assert_equal "app_check_failed", code
        end

        test "after every session is ended the token is invalid_token, and a fresh Firebase token signs in again" do
          sign_in_to_app
          token = app_token
          @reader.sessions.destroy_all

          get "/api/v1/my/lists", headers: app_headers(token)
          assert_response :unauthorized
          assert_equal "invalid_token", code

          sign_in_to_app
          assert_response :created
          get "/api/v1/my/lists", headers: app_headers(app_token)
          assert_response :success
        end

        # --- the log -----------------------------------------------------------------

        test "signing in and out each write one line, without a token" do
          jwt = firebase_token

          lines = capture_log_lines { sign_in_to_app(jwt) }
          token = app_token
          assert_equal ["event=api_app_session_created user_id=#{@reader.id} client=ios provider=google"], lines.grep(/\Aevent=/)
          refute_includes lines.join("\n"), token
          refute_includes lines.join("\n"), jwt

          lines = capture_log_lines { delete "/api/v1/app/session", headers: app_headers(token) }
          assert_equal ["event=api_app_session_ended user_id=#{@reader.id} client=ios"], lines.grep(/\Aevent=/)
          refute_includes lines.join("\n"), token

          lines = capture_log_lines { delete "/api/v1/app/session", headers: app_headers(token) }
          assert_empty lines.grep(/\Aevent=/)
        end
      end
    end
  end
end
