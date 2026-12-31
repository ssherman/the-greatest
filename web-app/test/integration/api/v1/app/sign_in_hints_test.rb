require "test_helper"

module Api
  module V1
    module App
      class SignInHintsTest < ActionDispatch::IntegrationTest
        setup do
          host! Rails.application.config.domains[:books].to_s.split(",").first
          ::Services::Api::AppCheck.reset_key_cache!
          AppCheckTokenHelper.configure!
        end

        teardown { ::Services::Api::AppCheck.reset_key_cache! }

        def hint(params, headers: AppCheckTokenHelper.header)
          post "/api/v1/app/sign_in_hint", params: params, headers: headers, as: :json
        end

        test "a Google account's email answers its provider and label" do
          hint({email: users(:google_user).email})

          assert_response :success
          assert_equal({"data" => {"provider" => "google", "label" => "Google"}}, response.parsed_body)
        end

        test "a password account and an unknown address both answer data: null" do
          [users(:password_user).email, "no-such-account@example.com"].each do |email|
            hint({email: email})

            assert_response :success
            assert_equal({"data" => nil}, response.parsed_body)
          end
        end

        test "an email that is missing, blank, over-long, not a string or holds a null byte is invalid_parameter" do
          too_long = "#{"a" * 243}@example.com"
          assert_equal 255, too_long.length

          [{}, {email: ""}, {email: "  "}, {email: too_long}, {email: ["a@example.com"]}, {email: {a: "b"}}, {email: "a\u0000@example.com"}].each do |params|
            hint(params)

            assert_response :bad_request, params.inspect
            assert_equal "invalid_parameter", response.parsed_body["code"]
            assert_includes response.parsed_body["detail"], "email"
          end
        end

        test "an email of 254 characters is accepted" do
          hint({email: "#{"a" * 242}@example.com"})

          assert_response :success
        end

        test "space around the address is ignored, and does not count towards its length" do
          hint({email: " #{users(:google_user).email} "})
          assert_response :success
          assert_equal "google", response.parsed_body.dig("data", "provider")

          hint({email: "#{"a" * 242}@example.com  "})
          assert_response :success
        end

        test "without App Check it is app_check_failed and nothing is looked up" do
          ::Services::AuthProviderHint.expects(:call).never

          hint({email: users(:google_user).email}, headers: {})

          assert_response :unauthorized
          assert_equal "app_check_failed", response.parsed_body["code"]
        end

        test "the 21st hint in a minute from one address is a 429" do
          freeze_time do
            20.times do
              hint({email: "someone@example.com"})
              assert_response :success
            end
            hint({email: "someone@example.com"})

            assert_response :too_many_requests
            assert response.headers["Retry-After"].present?
          end
        end
      end
    end
  end
end
