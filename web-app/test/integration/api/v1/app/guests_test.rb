require "test_helper"

module Api
  module V1
    module App
      class GuestsTest < ActionDispatch::IntegrationTest
        setup do
          host! Rails.application.config.domains[:books].to_s.split(",").first
          ::Services::Api::AppCheck.reset_key_cache!
          AppCheckTokenHelper.configure!
        end

        teardown { ::Services::Api::AppCheck.reset_key_cache! }

        def code = response.parsed_body["code"]

        # Every info line the block logs.
        def capture_log_lines
          lines = []
          Rails.logger.stubs(:info).with { |message| lines << message.to_s }
          yield
          lines
        end

        test "a verified app gets a pass that then reads the catalogue" do
          freeze_time do
            post "/api/v1/app/guest", headers: AppCheckTokenHelper.header

            assert_response :created
            assert_includes response.headers["Cache-Control"], "no-store"
            assert_equal ["data"], response.parsed_body.keys
            data = response.parsed_body["data"]
            assert_equal %w[expires_at token], data.keys.sort
            assert_equal 90.days.from_now.change(usec: 0), Time.iso8601(data["expires_at"])

            get "/api/v1/books", headers: AppCheckTokenHelper.header.merge(bearer(data["token"]))
            assert_response :success
          end
        end

        test "without a valid App Check token it is app_check_failed" do
          [{}, AppCheckTokenHelper.header("sub" => "1:1:ios:other")].each do |headers|
            post "/api/v1/app/guest", headers: headers

            assert_response :unauthorized
            assert_equal "app_check_failed", code
          end
        end

        test "missing keys answer 503" do
          ::Services::Api::AppCheck.reset_key_cache!
          AppCheckTokenHelper.stub_key_fetch_failure!

          post "/api/v1/app/guest", headers: AppCheckTokenHelper.header

          assert_response :service_unavailable
          assert_equal "service_unavailable", code
        end

        test "a refused App Check token logs its reason and not the token" do
          headers = AppCheckTokenHelper.header("sub" => "1:1:ios:other")
          lines = capture_log_lines { post "/api/v1/app/guest", headers: headers }

          assert_equal ["event=api_app_check_refused reason=wrong_app"], lines.grep(/\Aevent=/)
          refute_includes lines.join("\n"), headers["X-Firebase-AppCheck"]
        end

        test "a request with no App Check token, or a blank one, logs no refusal" do
          [{}, {"X-Firebase-AppCheck" => ""}, {"X-Firebase-AppCheck" => "  "}].each do |headers|
            lines = capture_log_lines { post "/api/v1/app/guest", headers: headers }

            assert_equal "app_check_failed", code
            assert_empty lines.grep(/\Aevent=/)
          end
        end

        test "the 601st pass in a minute from one address is a 429, and another address is unaffected" do
          freeze_time do
            600.times do
              post "/api/v1/app/guest", headers: AppCheckTokenHelper.header
              assert_response :created
            end
            post "/api/v1/app/guest", headers: AppCheckTokenHelper.header

            assert_response :too_many_requests
            assert_equal "rate_limited", code
            assert response.headers["Retry-After"].present?
            assert_equal %w[600 0], response.headers.values_at("X-RateLimit-Limit", "X-RateLimit-Remaining")

            post "/api/v1/app/guest", headers: AppCheckTokenHelper.header.merge("REMOTE_ADDR" => "203.0.113.9")
            assert_response :created
          end
        end
      end
    end
  end
end
