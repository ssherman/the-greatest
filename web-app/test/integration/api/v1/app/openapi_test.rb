require "test_helper"

module Api
  module V1
    module App
      class OpenapiTest < ActionDispatch::IntegrationTest
        setup { host! Rails.application.config.domains[:books].to_s.split(",").first }

        test "serves the app document without credentials, cacheable, with the current host as its server" do
          get "/api/v1/app/openapi.json"

          assert_response :success
          body = response.parsed_body
          assert_equal [{"url" => "https://#{host}"}], body["servers"]
          assert_equal %w[createAppGuest createAppSession createAppSignInHint deleteAppSession getAppMe getAppOpenapi],
            ::Api::OpenapiDocument.operations(body).map(&:operation_id).sort
          assert_match(/public/, response.headers["Cache-Control"])
          assert_match(/max-age=3600/, response.headers["Cache-Control"])
          assert_nil response.headers["Set-Cookie"]
          # A cached copy would hand one caller's remaining count to the next.
          assert_nil response.headers["X-RateLimit-Limit"]
        end

        test "it is where an app problem's type points" do
          post "/api/v1/app/guest"
          assert_equal "app_check_failed", response.parsed_body["code"]

          get response.parsed_body["type"]

          assert_response :success
          assert_equal "The Greatest API (mobile app)", response.parsed_body.dig("info", "title")
        end

        test "it shares the per-address window of requests without a token" do
          Rails.application.config.x.api.stubs(:unauthenticated_per_minute).returns(1)

          freeze_time do
            get "/api/v1/openapi.json"
            assert_response :success
            get "/api/v1/app/openapi.json"

            assert_response :too_many_requests
            assert_equal "rate_limited", response.parsed_body["code"]
            refute_match(/public/, response.headers["Cache-Control"].to_s)
          end
        end

        test "it is not served on another site" do
          host! Rails.application.config.domains[:music].to_s.split(",").first

          get "/api/v1/app/openapi.json"

          assert_response :not_found
        end

        test "the public document does not mention the app's endpoints" do
          get "/api/v1/openapi.json"

          assert_empty response.parsed_body["paths"].keys.grep(%r{/app/})
        end
      end
    end
  end
end
