require "test_helper"

module Api
  module V1
    module App
      class MeTest < ActionDispatch::IntegrationTest
        setup do
          host! Rails.application.config.domains[:books].to_s.split(",").first
          ::Services::Api::AppCheck.reset_key_cache!
          AppCheckTokenHelper.configure!
        end

        teardown { ::Services::Api::AppCheck.reset_key_cache! }

        test "an app reader gets their id, name, email and provider" do
          user = users(:google_user)

          get "/api/v1/app/me", headers: AppCheckTokenHelper.reader_headers(user)

          assert_response :success
          assert_equal({"data" => {"id" => user.id, "name" => user.name, "email" => user.email, "provider" => "google"}},
            response.parsed_body)
        end

        test "a guest gets sign_in_required" do
          get "/api/v1/app/me", headers: AppCheckTokenHelper.guest_headers

          assert_response :unauthorized
          assert_equal "sign_in_required", response.parsed_body["code"]
        end

        test "a member's personal token is refused, with or without App Check" do
          [bearer(ApiTokenSecrets::MEMBER), AppCheckTokenHelper.header.merge(bearer(ApiTokenSecrets::MEMBER))].each do |headers|
            get "/api/v1/app/me", headers: headers

            assert_response :forbidden
            assert_equal "forbidden", response.parsed_body["code"]
          end
        end
      end
    end
  end
end
