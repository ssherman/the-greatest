# frozen_string_literal: true

require "test_helper"

# What reaches Sentry from a real request. show_exceptions is :rescuable in
# test, so an unhandled error also comes out of the request here.
class ErrorTrackingRequestTest < ActionDispatch::IntegrationTest
  setup { host! Rails.application.config.domains[:books].split(",").first }

  test "an unhandled error is reported once, with the site, the user and the request id" do
    user = users(:regular_user)
    sign_in_as(user, stub_auth: true)
    MyListsController.any_instance.stubs(:index).raises(RuntimeError, "boom")

    with_error_tracking do
      assert_raises(RuntimeError) { get my_lists_path }

      report = sentry_reports.sole
      assert_equal "books", report.dig("tags", "site")
      assert_equal({"id" => user.id}, report["user"])
      assert_predicate report.dig("tags", "request_id"), :present?
      assert_match %r{/my/lists\z}, report.dig("request", "url")
    end
  end

  test "an API error carries the token's user id" do
    Api::V1::Books::BooksController.any_instance.stubs(:show).raises(RuntimeError, "boom")

    with_error_tracking do
      assert_raises(RuntimeError) do
        get "/api/v1/books/anything", headers: {"Authorization" => "Bearer #{ApiTokenSecrets::MEMBER}"}
      end

      assert_equal({"id" => users(:regular_user).id}, sentry_reports.sole["user"])
    end
  end

  test "an anonymous error carries no user" do
    PagesController.any_instance.stubs(:privacy).raises(RuntimeError, "boom")

    with_error_tracking do
      assert_raises(RuntimeError) { get privacy_policy_path }

      assert_predicate sentry_reports.sole["user"], :blank?
    end
  end

  test "a 404 is not reported" do
    with_error_tracking do
      get "/no-such-page-anywhere"
      assert_response :not_found
      sign_in_as(users(:regular_user), stub_auth: true)
      get my_list_path(0)
      assert_response :not_found

      assert_empty sentry_transport.envelopes
      assert_empty sentry_reports
    end
  end

  test "a successful request sends nothing at all" do
    with_error_tracking do
      get privacy_policy_path
      assert_response :success

      assert_empty sentry_transport.envelopes
      assert_empty sentry_reports
    end
  end

  # The secrets are generated: a report quotes the source lines around each
  # stack frame, so literals written here would show up as this test's own code.
  test "nothing private is in the report" do
    user = users(:regular_user)
    query, body, cookie, referrer = Array.new(4) { SecureRandom.hex(12) }
    ip = "203.0.113.#{rand(10..250)}"
    sign_in_as(user, stub_auth: true)
    cookies[:probe] = cookie
    MyListsController.any_instance.stubs(:create).raises(RuntimeError, "failed for #{user.email}")

    with_error_tracking do
      assert_raises(RuntimeError) do
        post my_lists_path(probe: query), params: {name: body}, headers: {
          "Referer" => "https://x.test/?q=#{referrer}",
          "CF-Connecting-IP" => ip,
          "X-Forwarded-For" => ip,
          "User-Agent" => "ProbeBrowser/1.0"
        }
      end

      report = sentry_reports.sole
      [query, body, cookie, referrer, ip, user.email].each { |secret| refute_includes report.to_json, secret }
      assert_equal "ProbeBrowser/1.0", report.dig("request", "headers", "User-Agent")
      assert_equal "failed for [email] (RuntimeError)", report.dig("exception", "values", 0, "value")
    end
  end

  test "Sentry being down does not change what the visitor gets" do
    PagesController.any_instance.stubs(:privacy).raises(RuntimeError, "boom")

    with_error_tracking do
      Sentry::DummyTransport.any_instance.stubs(:send_event).raises(Sentry::ExternalError, "sentry is down")

      error = assert_raises(RuntimeError) { get privacy_policy_path }
      assert_equal "boom", error.message
    end
  end

  test "mail queued from the web process carries no Sentry data" do
    original = ActionMailer::MailDeliveryJob.queue_adapter
    ActionMailer::MailDeliveryJob.queue_adapter = :sidekiq

    with_error_tracking do
      job = ActionMailer::MailDeliveryJob.new("SystemMailer", "smoke_test", "deliver_now", args: [])

      assert_not_includes job.serialize.keys, "_sentry"
    end
  ensure
    ActionMailer::MailDeliveryJob.queue_adapter = original
  end
end
