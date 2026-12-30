# frozen_string_literal: true

require "test_helper"

module Books
  module OpenLibrary
    class AdminLookupTest < ActiveSupport::TestCase
      BASE_URL = "http://open-library.test:8080"

      CALLS = {
        work: ->(lookup) { lookup.work("OL1W") },
        author: ->(lookup) { lookup.author("OL1A") },
        edition: ->(lookup) { lookup.edition("OL1M") },
        editions_page: ->(lookup) { lookup.editions_page("OL1W", limit: 25, offset: 0) },
        author_works_page: ->(lookup) { lookup.author_works_page("OL1A", limit: 25, offset: 0) },
        identifier_hits: ->(lookup) { lookup.identifier_hits("isbn13", "978") }
      }.freeze

      def not_found(body) = Exceptions::NotFoundError.new("Not found", 404, body)

      CALLS.each do |name, call|
        test "##{name}: an unknown record stays a NotFoundError" do
          client = stub
          client.stubs(name).raises(not_found('{"detail":"unknown thing: OL999M"}'))

          assert_raises(Exceptions::NotFoundError) { call.call(AdminLookup.new(client: client)) }
        end

        test "##{name}: a 404 that is not the service's unknown reply is a missing route" do
          client = stub
          client.stubs(name).raises(not_found('{"detail":"Not Found"}'))

          assert_raises(Exceptions::RouteMissingError) { call.call(AdminLookup.new(client: client)) }
        end
      end

      test "a missing route keeps the status code and body, whatever the body is" do
        ['{"detail":"Not Found"}', '{"detail":["unknown "]}', '["unknown "]',
          '{"detail":"route unknown here"}', '{"detail":"unknownroute"}', "5", "<html>404</html>", "", nil].each do |body|
          client = stub
          client.stubs(:edition).raises(not_found(body))

          error = assert_raises(Exceptions::RouteMissingError, body.inspect) { AdminLookup.new(client: client).edition("OL1M") }
          assert_equal [404, body], [error.status_code, error.response_body]
        end
      end

      test "RouteMissingError is a direct HttpError, so no 404 or server rescue catches it" do
        assert_equal Exceptions::HttpError, Exceptions::RouteMissingError.superclass
      end

      test "every lookup passes its arguments through and returns the client's answer" do
        client = mock
        client.expects(:work).with("OL1W").returns(:work)
        client.expects(:author).with("OL1A").returns(:author)
        client.expects(:edition).with("OL1M").returns(:edition)
        client.expects(:editions_page).with("OL1W", limit: 25, offset: 0, language: "eng", year: 1904).returns(:page)
        client.expects(:author_works_page).with("OL1A", limit: 25, offset: 25).returns(:shelf)
        client.expects(:identifier_hits).with("isbn13", "978").returns(:hits)
        lookup = AdminLookup.new(client: client)

        assert_equal [:work, :author, :edition, :page, :shelf, :hits], [
          lookup.work("OL1W"), lookup.author("OL1A"), lookup.edition("OL1M"),
          lookup.editions_page("OL1W", limit: 25, offset: 0, language: "eng", year: 1904),
          lookup.author_works_page("OL1A", limit: 25, offset: 25), lookup.identifier_hits("isbn13", "978")
        ]
      end

      test "the default client has its own breaker, not the jobs' one" do
        assert_equal "books:open_library:admin", AdminLookup::BREAKER_KEY

        breaker = AdminLookup.new.send(:client).base_client.breaker

        assert_equal "books:open_library:admin", breaker.key
      end

      test "a 200 that is not JSON surfaces as the client's ParseError" do
        client = Client.new(
          config: Configuration.new(base_url: BASE_URL),
          breaker: CircuitBreaker.new(key: "test:open_library:admin_lookup", failure_threshold: 5, cooldown: 60, redis: FakeRedis.new)
        )
        stub_request(:get, "#{BASE_URL}/works/OL1W").to_return(status: 200, body: "<html><body>Sign in</body></html>")

        assert_raises(Exceptions::ParseError) { AdminLookup.new(client: client).work("OL1W") }
      end
    end
  end
end
