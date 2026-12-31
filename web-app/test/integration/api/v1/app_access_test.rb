require "test_helper"

module Api
  module V1
    # The mobile app calling the books API over HTTP: which credentials get in,
    # what each caller may do, and which rate-limit window each request counts on.
    class AppAccessTest < ActionDispatch::IntegrationTest
      RateLimiter = ::Services::Api::RateLimiter

      setup do
        host! Rails.application.config.domains[:books].to_s.split(",").first
        ::Services::Api::AppCheck.reset_key_cache!
        AppCheckTokenHelper.configure!
        @non_member = users(:user_with_expired_membership)
      end

      teardown { ::Services::Api::AppCheck.reset_key_cache! }

      def code = response.parsed_body["code"]

      def guest_pass = ::Services::Api::GuestPasses.issue[:token]

      def dead_app_token = "tga_#{"x" * 40}"

      def wrong_app_headers(bearer = guest_pass)
        AppCheckTokenHelper.header("sub" => "1:1:ios:other").merge("Authorization" => "Bearer #{bearer}")
      end

      # Every address reads as having used up its failure window.
      def exhaust_failure_window
        window = RateLimiter::Window.new(limit: 60, remaining: 0, reset_at: 30.seconds.from_now, exceeded: true)
        RateLimiter.stubs(:peek_unauthenticated).returns(RateLimiter::Verdict.new(minute: window, day: nil))
      end

      def lower_tier(tier, per_minute:)
        config = Rails.application.config.x.api
        limits = config.rate_limits.merge(tier => {per_minute: per_minute, per_day: 100})
        config.stubs(:rate_limits).returns(limits)
      end

      # Yields a sample for each kind of path parameter, by the segment before it.
      # The searches answer with a hit, so their row rendering runs too.
      def with_catalogue_for_every_operation
        book, author = books_books(:war_and_peace), books_authors(:tolstoy)
        ranking = ranking_configurations(:books_global)
        RankedItem.create!(item: book, ranking_configuration: ranking, rank: 1, score: 100)
        RankedItem.create!(item: author, ranking_configuration: ranking_configurations(:books_authors_global), rank: 1, score: 100)
        list = ::Books::List.create!(name: "Guest sweep list", status: :active)
        ListItem.create!(list: list, listable: book, position: 1)
        RankedList.create!(list: list, ranking_configuration: ranking, weight: 10)

        ::Search::Books::Search::BookGeneral.stubs(:call).returns([{id: book.id.to_s, score: 1.0, source: {}}])
        ::Search::Books::Search::BookSimilar.stubs(:call).returns([{id: books_books(:crime_and_punishment).id.to_s, score: 1.0, source: {}}])
        ::Search::Books::Search::AuthorGeneral.stubs(:call).returns([{id: author.id.to_s, score: 1.0, source: {}}])
        ::Search::Books::Search::BookAdvanced.stubs(:call).returns({ids: [book.id], total: 1, total_relation: "eq"})

        yield({"books" => book.slug, "authors" => author.slug, "categories" => "novels",
               "lists" => list.id, "ranking_configurations" => ranking.id})
      end

      # --- who gets in -----------------------------------------------------------

      test "a guest reads the catalogue" do
        get "/api/v1/books", headers: AppCheckTokenHelper.guest_headers

        assert_response :success
        assert_equal "300", response.headers["X-RateLimit-Limit"]
        assert_equal "299", response.headers["X-RateLimit-Remaining"]
        assert_equal "20000", response.headers["X-RateLimit-Daily-Limit"]
      end

      test "a non-member reader reads the catalogue and their library" do
        refute @non_member.member?
        headers = AppCheckTokenHelper.reader_headers(@non_member)

        get "/api/v1/books", headers: headers
        assert_response :success
        assert_equal "300", response.headers["X-RateLimit-Limit"]
        assert_equal "30000", response.headers["X-RateLimit-Daily-Limit"]

        get "/api/v1/my/lists", headers: headers
        assert_response :success
        assert_operator response.parsed_body["meta"]["total_count"], :>=, 4, "the default lists are there"
      end

      test "a non-member reader adds a book to their read list and takes it off" do
        headers = AppCheckTokenHelper.reader_headers(@non_member)
        slug = books_books(:war_and_peace).slug

        post "/api/v1/my/lists/read/books", params: {books: [slug]}, headers: headers, as: :json
        assert_response :success
        get "/api/v1/my/lists/read/books", headers: headers
        assert_equal [slug], response.parsed_body["data"].map { |row| row["book"]["slug"] }

        delete "/api/v1/my/lists/read/books?books=#{slug}", headers: headers
        assert_response :success
      end

      test "a verified app with no bearer token is unauthenticated" do
        get "/api/v1/books", headers: AppCheckTokenHelper.header

        assert_response :unauthorized
        assert_equal "unauthenticated", code
      end

      test "a verified app with no bearer token is told what the app sends, and anyone else about personal tokens" do
        get "/api/v1/books", headers: AppCheckTokenHelper.header
        assert_equal "A guest pass or an app token is required. Send it as `Authorization: Bearer <token>`.", response.parsed_body["detail"]
        assert_equal "Bearer", response.headers["WWW-Authenticate"]

        get "/api/v1/books"
        assert_equal "Send a personal access token as `Authorization: Bearer <token>`.", response.parsed_body["detail"]
      end

      test "a bad App Check token is app_check_failed and never a guest" do
        get "/api/v1/books", headers: wrong_app_headers

        assert_response :unauthorized
        assert_equal "app_check_failed", code
        assert_equal "This request could not be verified as coming from the app.", response.parsed_body["detail"]
        assert_nil response.headers["WWW-Authenticate"]
      end

      test "a guest pass without an App Check token is app_check_failed" do
        get "/api/v1/books", headers: bearer(guest_pass)

        assert_response :unauthorized
        assert_equal "app_check_failed", code
      end

      test "missing keys answer 503" do
        ::Services::Api::AppCheck.reset_key_cache!
        AppCheckTokenHelper.stub_key_fetch_failure!

        get "/api/v1/books", headers: AppCheckTokenHelper.guest_headers

        assert_response :service_unavailable
        assert_equal "service_unavailable", code
        assert_nil response.headers["WWW-Authenticate"]
      end

      test "app credentials are a 401 on MCP and the admin API" do
        [AppCheckTokenHelper.guest_headers, AppCheckTokenHelper.reader_headers(users(:admin_user))].each do |headers|
          ["/api/mcp", "/api/mcp/admin"].each do |path|
            post path, params: {jsonrpc: "2.0", id: 1, method: "tools/list"}, headers: headers, as: :json
            assert_response :unauthorized, path
          end

          get "/api/v1/admin/books?q=war", headers: headers
          assert_response :unauthorized
        end
      end

      # --- what a guest is told ----------------------------------------------------

      test "a guest is told to sign in for the library, their rankings and hide_read" do
        ::Books::SavedSearchQuery.expects(:call).never
        ranking = ranking_configurations(:books_user_shared).id

        ["/api/v1/my/lists", "/api/v1/my/ranking_configurations", "/api/v1/my/ranking_configurations/#{ranking}",
          "/api/v1/my/ranking_configurations/#{ranking}/available_lists", "/api/v1/discover/books?hide_read=true"].each do |path|
          get path, headers: AppCheckTokenHelper.guest_headers
          assert_response :unauthorized, path
          assert_equal "sign_in_required", code, path
          assert_equal "Sign in to use this.", response.parsed_body["detail"], path
        end
      end

      test "a guest is told to sign in before writing anything" do
        post "/api/v1/my/lists", params: {name: "x"}, headers: AppCheckTokenHelper.guest_headers, as: :json
        assert_response :unauthorized
        assert_equal "sign_in_required", code

        post "/api/v1/my/ranking_configurations", params: {name: "x"}, headers: AppCheckTokenHelper.guest_headers, as: :json
        assert_response :unauthorized
        assert_equal "sign_in_required", code
      end

      test "a guest can discover books without hide_read, and a reader with it" do
        ::Search::Books::Search::BookAdvanced.stubs(:call).returns({ids: [], total: 0, total_relation: "eq"})

        ["/api/v1/discover/books", "/api/v1/discover/books?hide_read=false"].each do |path|
          get path, headers: AppCheckTokenHelper.guest_headers
          assert_response :success, path
        end

        get "/api/v1/discover/books?hide_read=true", headers: AppCheckTokenHelper.reader_headers(@non_member)
        assert_response :success
      end

      test "a guest sees a global ranking and a shared one, and a private one is a 404" do
        headers = AppCheckTokenHelper.guest_headers
        expected = {books_global: 200, books_user_shared: 200, books_user: 404}

        expected.each do |fixture, status|
          id = ranking_configurations(fixture).id
          ["/api/v1/ranking_configurations/#{id}", "/api/v1/ranking_configurations/#{id}/books"].each do |path|
            get path, headers: headers
            assert_response status, "#{fixture} #{path}"
          end
        end
      end

      test "a ranking with no owner that is not global is a 404 for a guest" do
        orphan = ranking_configurations(:books_user)
        orphan.update_columns(user_id: nil)

        get "/api/v1/ranking_configurations/#{orphan.id}", headers: AppCheckTokenHelper.guest_headers

        assert_response :not_found
      end

      test "a reader sees their own private ranking" do
        config = ranking_configurations(:books_user)

        get "/api/v1/ranking_configurations/#{config.id}", headers: AppCheckTokenHelper.reader_headers(config.user)

        assert_response :success
      end

      test "an app reader cannot create a ranking" do
        post "/api/v1/my/ranking_configurations", params: {name: "x"}, headers: AppCheckTokenHelper.reader_headers(users(:regular_user)), as: :json

        assert_response :forbidden
        assert_equal "insufficient_scope", code
      end

      # Runs over the document, not a list kept here, so an endpoint added later
      # that assumes there is a user fails this without anyone thinking of guests.
      # Only 200 and sign_in_required pass: a 404 would mean the made-up address
      # never reached the code. A new kind of path parameter needs a sample below.
      test "every operation of the public document answers a guest, with the data or a request to sign in" do
        with_catalogue_for_every_operation do |samples|
          headers = AppCheckTokenHelper.guest_headers

          ::Api::OpenapiDocument.operations(::Api::OpenapiDocument.raw(:public)).each do |operation|
            path = operation.path.gsub(%r{([^/]+)/\{\w+\}}) { "#{$1}/#{samples.fetch($1)}" }
            path += "?q=war" if operation.path.start_with?("/api/v1/search/")
            public_send(operation.http_method, path, headers: headers)

            label = "#{operation.operation_id} #{path}: #{response.status} #{response.body.first(200)}"
            assert_operator response.status, :<, 500, label
            assert_includes [[200, nil], [401, "sign_in_required"]], [response.status, code], label
          end
        end
      end

      test "error tracking is told who a reader is, and nothing for a guest" do
        ErrorTracking.expects(:identify).with(@non_member.id).once

        get "/api/v1/books", headers: AppCheckTokenHelper.guest_headers
        assert_response :success
        get "/api/v1/books", headers: AppCheckTokenHelper.reader_headers(@non_member)
        assert_response :success
      end

      # --- which window counts -----------------------------------------------------

      test "two installs behind one address each keep their own allowance" do
        lower_tier(:app_guest, per_minute: 3)
        one = AppCheckTokenHelper.guest_headers
        two = AppCheckTokenHelper.guest_headers

        freeze_time do
          3.times do
            get "/api/v1/books?per_page=1", headers: one
            assert_response :success
          end
          get "/api/v1/books?per_page=1", headers: one
          assert_response :too_many_requests
          assert_equal "3", response.headers["X-RateLimit-Limit"]
          assert response.headers["Retry-After"].present?

          get "/api/v1/books?per_page=1", headers: two
          assert_response :success
        end
      end

      test "the guest address ceiling answers 429 with its own headers, for that address only" do
        Rails.application.config.x.api.stubs(:app_guest_address_per_minute).returns(2)

        freeze_time do
          2.times do
            get "/api/v1/books?per_page=1", headers: AppCheckTokenHelper.guest_headers(ip: "203.0.113.7")
            assert_response :success
          end
          get "/api/v1/books?per_page=1", headers: AppCheckTokenHelper.guest_headers(ip: "203.0.113.7")
          assert_response :too_many_requests
          assert_equal "rate_limited", code
          assert_equal %w[2 0], response.headers.values_at("X-RateLimit-Limit", "X-RateLimit-Remaining")
          assert response.headers["Retry-After"].present?

          get "/api/v1/books?per_page=1", headers: AppCheckTokenHelper.guest_headers(ip: "203.0.113.8")
          assert_response :success
        end
      end

      test "an install over its own limit stops counting on its address, so its neighbour is still served" do
        lower_tier(:app_guest, per_minute: 3)
        Rails.application.config.x.api.stubs(:app_guest_address_per_minute).returns(5)
        looping = AppCheckTokenHelper.guest_headers(ip: "203.0.113.7")

        freeze_time do
          statuses = Array.new(10) do
            get "/api/v1/books?per_page=1", headers: looping
            response.status
          end
          assert_equal [200] * 3 + [429] * 7, statuses
          assert_equal "3", response.headers["X-RateLimit-Limit"]
          assert_equal 2, RateLimiter.peek_ip(:app_guest_address, "203.0.113.7").minute.remaining

          get "/api/v1/books?per_page=1", headers: AppCheckTokenHelper.guest_headers(ip: "203.0.113.7")
          assert_response :success
        end
      end

      test "a 429 from the guest address ceiling carries no daily headers" do
        Rails.application.config.x.api.stubs(:app_guest_address_per_minute).returns(0)

        get "/api/v1/books?per_page=1", headers: AppCheckTokenHelper.guest_headers

        assert_response :too_many_requests
        assert_equal "0", response.headers["X-RateLimit-Limit"]
        assert response.headers["Retry-After"].present?
        assert_empty response.headers.to_h.keys.grep(/\Ax-ratelimit-daily/i)
      end

      test "a signed-in reader is not held to the guest address ceiling" do
        Rails.application.config.x.api.stubs(:app_guest_address_per_minute).returns(0)

        get "/api/v1/books", headers: AppCheckTokenHelper.reader_headers(@non_member)

        assert_response :success
      end

      test "an address over the failure window still serves a valid app request" do
        exhaust_failure_window

        get "/api/v1/books", headers: AppCheckTokenHelper.guest_headers
        assert_response :success
        get "/api/v1/books", headers: AppCheckTokenHelper.reader_headers(@non_member)
        assert_response :success
      end

      test "an address over the failure window is refused when App Check does not verify" do
        exhaust_failure_window

        get "/api/v1/books", headers: wrong_app_headers

        assert_response :too_many_requests
        assert_equal "60", response.headers["X-RateLimit-Limit"]
        assert response.headers["Retry-After"].present?
      end

      test "an address over the failure window is refused without an App Check header before any lookup" do
        exhaust_failure_window
        ::Services::Api::Authenticator.expects(:call).never

        [bearer(guest_pass), bearer(ApiTokenSecrets::MEMBER)].each do |headers|
          get "/api/v1/books", headers: headers
          assert_response :too_many_requests
        end
      end

      test "a connector range's exhausted failure window refuses unverified app requests only" do
        address = "160.79.104.9"
        freeze_time do
          3_001.times { RateLimiter.hit_unauthenticated(address) }

          get "/api/v1/books", headers: AppCheckTokenHelper.guest_headers(ip: address)
          assert_response :success
          get "/api/v1/books", headers: wrong_app_headers.merge("REMOTE_ADDR" => address)
          assert_response :too_many_requests
        end
      end

      test "an App Check header does not get a personal token past the failure window" do
        headers = AppCheckTokenHelper.header.merge(bearer(ApiTokenSecrets::MEMBER))
        get "/api/v1/books", headers: headers
        assert_response :success
        assert_equal "60", response.headers["X-RateLimit-Limit"]

        exhaust_failure_window
        get "/api/v1/books", headers: headers
        assert_response :too_many_requests
      end

      test "an App Check header does not buy a personal token a lookup once over the failure window" do
        exhaust_failure_window
        ::Services::Api::Tokens.expects(:authenticate).never

        ["Bearer tg_#{"z" * 40}", "bearer  #{ApiTokenSecrets::MEMBER} "].each do |authorization|
          get "/api/v1/books", headers: AppCheckTokenHelper.header.merge("Authorization" => authorization)
          assert_response :too_many_requests
          assert_equal "rate_limited", code
        end
      end

      test "a key outage answers 503 and counts on no window" do
        ::Services::Api::AppCheck.reset_key_cache!
        AppCheckTokenHelper.stub_key_fetch_failure!
        headers = AppCheckTokenHelper.guest_headers

        freeze_time do
          statuses = Array.new(61) do
            get "/api/v1/books", headers: headers
            response.status
          end
          assert_equal [503], statuses.uniq
          assert_equal 6_000, RateLimiter.peek_ip(:app_guest_address, "127.0.0.1").minute.remaining

          get "/api/v1/books", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_response :success
        end
      end

      test "a key outage is a 503 even from an address over the failure window" do
        ::Services::Api::AppCheck.reset_key_cache!
        AppCheckTokenHelper.stub_key_fetch_failure!
        exhaust_failure_window

        get "/api/v1/books", headers: AppCheckTokenHelper.guest_headers

        assert_response :service_unavailable
      end

      test "an App Check header off the app's paths does not put off the refusal" do
        exhaust_failure_window
        ::Services::Api::Authenticator.expects(:call).never

        get "/api/v1/admin/books?q=war", headers: AppCheckTokenHelper.guest_headers

        assert_response :too_many_requests
      end

      test "an expired app token counts on the guest address window, not the failure window" do
        headers = AppCheckTokenHelper.header.merge(bearer(dead_app_token))
        RateLimiter.expects(:hit_unauthenticated).never

        get "/api/v1/books", headers: headers

        assert_response :unauthorized
        assert_equal "invalid_token", code
        assert_equal "6000", response.headers["X-RateLimit-Limit"]
        assert_equal "5999", response.headers["X-RateLimit-Remaining"]
      end

      test "failed app tokens over the guest address ceiling are a 429" do
        Rails.application.config.x.api.stubs(:app_guest_address_per_minute).returns(1)

        freeze_time do
          statuses = Array.new(2) do
            get "/api/v1/books", headers: AppCheckTokenHelper.header.merge(bearer(dead_app_token))
            response.status
          end
          assert_equal [401, 429], statuses
          assert response.headers["Retry-After"].present?
        end
      end

      test "a request App Check refuses counts on the failure window" do
        freeze_time do
          statuses = Array.new(61) do
            get "/api/v1/books", headers: wrong_app_headers
            response.status
          end
          assert_equal [401] * 60 + [429], statuses

          get "/api/v1/books", headers: AppCheckTokenHelper.guest_headers
          assert_response :success
        end
      end

      # --- the credential endpoints -------------------------------------------------

      CREDENTIAL_ENDPOINTS = [
        [:post, "/api/v1/app/guest"], [:post, "/api/v1/app/session"],
        [:delete, "/api/v1/app/session"], [:post, "/api/v1/app/sign_in_hint"]
      ].freeze

      test "what App Check refuses on the credential endpoints counts on the failure window" do
        Rails.application.config.x.api.stubs(:unauthenticated_per_minute).returns(4)

        freeze_time do
          junk = [{}, AppCheckTokenHelper.header("sub" => "1:1:ios:other")]
          statuses = CREDENTIAL_ENDPOINTS.each_with_index.map do |(verb, path), i|
            public_send(verb, path, headers: junk[i % 2])
            assert_equal "app_check_failed", code, path
            assert_nil response.headers["X-RateLimit-Limit"], path
            response.status
          end
          assert_equal [401] * 4, statuses

          CREDENTIAL_ENDPOINTS.each do |verb, path|
            public_send(verb, path)
            assert_response :too_many_requests, path
            assert_equal %w[4 0], response.headers.values_at("X-RateLimit-Limit", "X-RateLimit-Remaining"), path
            assert response.headers["Retry-After"].present?, path
          end
        end
      end

      test "an address over the failure window still gets a guest pass with a valid App Check token" do
        Rails.application.config.x.api.stubs(:unauthenticated_per_minute).returns(1)

        freeze_time do
          2.times { post "/api/v1/app/guest" }
          assert_response :too_many_requests

          post "/api/v1/app/guest", headers: AppCheckTokenHelper.header
          assert_response :created
        end
      end

      test "a key outage on the credential endpoints is a 503 and counts on no window" do
        ::Services::Api::AppCheck.reset_key_cache!
        AppCheckTokenHelper.stub_key_fetch_failure!

        freeze_time do
          CREDENTIAL_ENDPOINTS.each do |verb, path|
            public_send(verb, path, headers: AppCheckTokenHelper.header)
            assert_response :service_unavailable, path
          end

          assert_equal 60, RateLimiter.peek_unauthenticated("127.0.0.1").minute.remaining
          assert_equal 6_000, RateLimiter.peek_ip(:app_guest_address, "127.0.0.1").minute.remaining
        end
      end
    end
  end
end
