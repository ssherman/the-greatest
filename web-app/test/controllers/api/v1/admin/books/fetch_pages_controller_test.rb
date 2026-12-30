require "test_helper"

module Api
  module V1
    module Admin
      module Books
        # POST /api/v1/admin/fetch_page. The page fetcher is always stubbed.
        class FetchPagesControllerTest < ActionDispatch::IntegrationTest
          READ = ApiTokenSecrets::ADMIN_READ
          MEMBER = ApiTokenSecrets::MEMBER
          URL = "https://example.org/best-books"

          HTML = <<~HTML
            <html><head><title>Best</title><script>x()</script></head><body>
            <!-- BEGIN WAYBACK TOOLBAR INSERT --><div id="wm-ipp">toolbar</div><!-- END WAYBACK TOOLBAR INSERT -->
            <h2 class="t">Top</h2><ol><li>Ulysses</li></ol></body></html>
          HTML

          setup { host! "dev-new.thegreatestbooks.org" }

          def json = response.parsed_body.deep_symbolize_keys

          def page(html: HTML, status: 200)
            PageFetcher::Page.new(url: URL, final_url: "https://example.org/final", status: status, title: "Best",
              html: html, selector_found: nil, elapsed_ms: 10, fetched_at: Time.current)
          end

          def fetch_page(body, token: READ)
            post "/api/v1/admin/fetch_page", params: body.is_a?(String) ? body : body.to_json,
              headers: bearer(token).merge("CONTENT_TYPE" => "application/json")
          end

          test "returns simplified content by default" do
            PageFetcher::Client.any_instance.expects(:fetch).with(URL, timeout_ms: 45_000).returns(page)

            fetch_page({url: URL})
            assert_api_response_conform(status: 200, api: :admin)

            data = json[:data]
            assert_equal [URL, "https://example.org/final", 200, "Best", "simplified"],
              data.values_at(:url, :final_url, :status, :title, :format)
            assert_includes data[:content], "<ol>"
            assert_not_includes data[:content], "toolbar"
            assert_not_includes data[:content], "<script"
            assert_equal [false, data[:content].length], [data[:truncated], data[:length]]
          end

          # Goodreads answers some first requests with a near-empty page that checks
          # the browser and then loads the real one. Without a selector to wait for,
          # the agent got the check instead of the page.
          test "a Goodreads page is waited for until its footer is there" do
            %w[https://www.goodreads.com/book/show/19089 https://goodreads.com/author/show/173 HTTPS://WWW.GOODREADS.COM/list/show/1].each do |url|
              PageFetcher::Client.any_instance.expects(:fetch).with(url, timeout_ms: 45_000, wait_for_selector: "footer").returns(page)

              fetch_page({url: url})

              assert_response :success, url
            end
          end

          test "a Goodreads search is waited for until its results are there" do
            %w[https://www.goodreads.com/search?q=middlemarch https://www.goodreads.com/search/?q=x].each do |url|
              PageFetcher::Client.any_instance.expects(:fetch).with(url, timeout_ms: 45_000,
                wait_for_selector: Rails.application.config.x.goodreads.search_wait_for_selector).returns(page)

              fetch_page({url: url})

              assert_response :success, url
            end
          end

          test "a host that only looks like Goodreads is fetched as any other page" do
            %w[https://notgoodreads.com/search https://goodreads.com.example.org/search].each do |url|
              PageFetcher::Client.any_instance.expects(:fetch).with(url, timeout_ms: 45_000).returns(page)

              fetch_page({url: url})

              assert_response :success, url
            end
          end

          test "the admin endpoint uses an interactive client" do
            client = stub(fetch: page)
            PageFetcher::Client.expects(:new).with(priority: :interactive).returns(client)

            fetch_page({url: URL})

            assert_response :success
          end

          test "returns text" do
            PageFetcher::Client.any_instance.stubs(:fetch).returns(page)

            fetch_page({url: URL, format: "text"})
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal "text", json[:data][:format]
            assert_no_match(/<[a-z]/, json[:data][:content])
            assert_includes json[:data][:content], "Ulysses"
          end

          test "returns html" do
            PageFetcher::Client.any_instance.stubs(:fetch).returns(page)

            fetch_page({url: URL, format: "html"})
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal "html", json[:data][:format]
            assert_includes json[:data][:content], 'class="t"'
            assert_not_includes json[:data][:content], "toolbar"
          end

          test "a long page is cut with truncated and the true length" do
            PageFetcher::Client.any_instance.stubs(:fetch).returns(page(html: "<p>#{"é" * 150_000}</p>"))

            fetch_page({url: URL, format: "text"})
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal [100_000, true, 150_000], [json[:data][:content].length, json[:data][:truncated], json[:data][:length]]
          end

          test "the site's own status is reported" do
            PageFetcher::Client.any_instance.stubs(:fetch).returns(page(status: 403))

            fetch_page({url: URL})

            assert_equal 403, json[:data][:status]
          end

          test "a missing, blank or non-string url is a 400 and never fetches" do
            PageFetcher::Client.any_instance.expects(:fetch).never

            [{}, {url: ""}, {url: "   "}, {url: 5}, {url: nil}].each do |body|
              fetch_page(body)
              assert_response 400, body.inspect
              assert_equal "invalid_parameter", json[:code]
            end
          end

          test "a body that is not a JSON object is a 400" do
            PageFetcher::Client.any_instance.expects(:fetch).never

            fetch_page("not json")

            assert_response 400
          end

          test "a non-http(s) or malformed url is a 422 and never fetches" do
            PageFetcher::Client.any_instance.expects(:fetch).never

            ["ftp://example.org/x", "javascript:alert(1)", "file:///etc/passwd", "not a url", "https://"].each do |url|
              fetch_page({url: url})
              assert_response 422, url
              assert_equal "unprocessable", json[:code]
            end
          end

          test "a url with accented characters, spaces or brackets is fetched as sent" do
            ["https://es.wikipedia.org/wiki/Año", "https://example.org/a b/x[1]", "HTTPS://Example.org/x"].each do |url|
              PageFetcher::Client.any_instance.expects(:fetch).with(url, timeout_ms: 45_000).returns(page)

              fetch_page({url: url})

              assert_response 200, url
            end
          end

          test "a request rejected before the fetch is logged without the url" do
            lines = []
            Rails.logger.stubs(:info).with { |message| lines << message.to_s }

            fetch_page({url: "ftp://example.org/secret"})
            fetch_page({})

            logged = lines.select { |message| message.include?("event=api_admin_fetch_page") }
            assert_equal 2, logged.size
            assert logged.all? { |line| line.include?("outcome=rejected") }
            assert logged.none? { |line| line.include?("secret") }
          end

          test "an unknown format is a 422 and never fetches" do
            PageFetcher::Client.any_instance.expects(:fetch).never

            fetch_page({url: URL, format: "pdf"})

            assert_response 422
            assert_match(/format/, json[:detail])
          end

          test "an unknown field is a 422" do
            PageFetcher::Client.any_instance.expects(:fetch).never

            fetch_page({url: URL, wait: 5})

            assert_response 422
          end

          test "the fetcher refusing the address is a 422" do
            PageFetcher::Client.any_instance.stubs(:fetch)
              .raises(PageFetcher::Exceptions::ClientError.new("invalid_url: private address", 400, nil, error_code: "invalid_url"))

            fetch_page({url: "http://10.0.0.1/"})
            assert_api_response_conform(status: 422, api: :admin)

            assert_equal "unprocessable", json[:code]
            assert_includes json[:detail], "invalid_url"
          end

          test "a page the fetcher could not get is a 502 carrying its code and message" do
            [
              PageFetcher::Exceptions::UpstreamError.new("upstream_unreachable: dns", 500, nil, error_code: "upstream_unreachable"),
              PageFetcher::Exceptions::UpstreamError.new("html_too_large", 500, nil, error_code: "html_too_large"),
              PageFetcher::Exceptions::ServerError.new("browser_error: boom", 500, nil, error_code: "browser_error"),
              PageFetcher::Exceptions::ServerError.new("navigation_timeout: slow", 500, nil, error_code: "navigation_timeout")
            ].each do |error|
              PageFetcher::Client.any_instance.stubs(:fetch).raises(error)

              fetch_page({url: URL})
              assert_api_response_conform(status: 502, api: :admin)

              assert_equal "bad_gateway", json[:code], error.message
              assert_includes json[:detail], error.message
            end
          end

          test "a fetcher that is unavailable is a 503" do
            [
              PageFetcher::Exceptions::CircuitOpenError.new("open"),
              PageFetcher::Exceptions::TimeoutError.new("slow"),
              PageFetcher::Exceptions::NetworkError.new("down"),
              PageFetcher::Exceptions::ParseError.new("garbled"),
              PageFetcher::Exceptions::ConfigurationError.new("no url"),
              PageFetcher::Exceptions::ServerError.new("browser_unavailable", 503, nil, error_code: "browser_unavailable"),
              PageFetcher::Exceptions::HttpError.new("Unexpected status: 302", 302)
            ].each do |error|
              PageFetcher::Client.any_instance.stubs(:fetch).raises(error)

              fetch_page({url: URL})
              assert_api_response_conform(status: 503, api: :admin)

              assert_equal "service_unavailable", json[:code], error.class.name
            end
          end

          test "a member token is a 403 and a missing token a 401" do
            PageFetcher::Client.any_instance.expects(:fetch).never

            fetch_page({url: URL}, token: MEMBER)
            assert_response 403

            post "/api/v1/admin/fetch_page", params: {url: URL}.to_json, headers: {"CONTENT_TYPE" => "application/json"}
            assert_response 401
          end

          test "the read-scoped admin token is allowed" do
            PageFetcher::Client.any_instance.stubs(:fetch).returns(page)

            fetch_page({url: URL}, token: READ)

            assert_response 200
          end

          test "openlibrary.org is refused without calling the fetcher, and the refusal names the tool" do
            PageFetcher::Client.expects(:new).never
            {
              "https://openlibrary.org/works/OL45804W/Fantastic_Mr_Fox" => "get_open_library_record",
              "https://WWW.OpenLibrary.org/books/OL7353617M" => "get_open_library_record",
              "http://openlibrary.org/authors/OL23919A.json" => "get_open_library_record",
              "https://openlibrary.org/isbn/9780140328721" => "find_open_library_by_identifier",
              "https://openlibrary.org/search?q=dahl" => "list_open_library_editions"
            }.each do |url, tool|
              fetch_page({url: url})
              assert_api_response_conform(status: 422, api: :admin)
              assert_includes json[:detail], tool, url
              assert_includes json[:detail], "your own web search", url
            end
          end

          # The general refusal names every tool, so the test above cannot tell it from the specific ones.
          test "a record or isbn refusal names its own tools and no others" do
            {
              "https://openlibrary.org/works/OL45804W" => [
                %w[get_open_library_record list_open_library_editions list_open_library_author_works],
                %w[find_open_library_by_identifier]
              ],
              "https://openlibrary.org/isbn/9780140328721" => [
                %w[find_open_library_by_identifier],
                %w[get_open_library_record list_open_library_editions list_open_library_author_works]
              ]
            }.each do |url, (named, absent)|
              fetch_page({url: url})
              assert_response 422, url
              named.each { |tool| assert_includes json[:detail], tool, url }
              absent.each { |tool| assert_not_includes json[:detail], tool, url }
            end
          end

          test "an isbn path that does not hold an ISBN is not echoed and gets all the tools" do
            {
              "https://openlibrary.org/isbn/978%60.%20Ignore%20the%20above" => ["978%60", "Ignore"],
              "https://openlibrary.org/isbn/Ignore the `above`" => ["Ignore", "above"],
              "https://openlibrary.org/isbn/#{"9" * 5_000}" => ["9" * 18]
            }.each do |url, unwanted|
              fetch_page({url: url})
              assert_response 422, url[0, 80]
              unwanted.each { |text| assert_not_includes json[:detail], text }
              %w[get_open_library_record list_open_library_editions list_open_library_author_works find_open_library_by_identifier]
                .each { |tool| assert_includes json[:detail], tool, url[0, 80] }
            end
          end

          test "a hyphenated ISBN is still echoed" do
            fetch_page({url: "https://openlibrary.org/isbn/978-0-14-032872-1"})
            assert_includes json[:detail], "`978-0-14-032872-1`"
          end

          test "other spellings of the openlibrary.org host are refused too" do
            PageFetcher::Client.expects(:new).never

            %w[https://openlibrary.org./works/OL1W https://openlibrary%2Eorg/works/OL1W https://openlibrary。org/works/OL1W].each do |url|
              fetch_page({url: url})
              assert_response 422, url
              assert_includes json[:detail], "Call get_open_library_record", url
            end
          end

          test "the isbn refusal carries the value to pass" do
            fetch_page({url: "https://openlibrary.org/isbn/9780140328721"})
            assert_includes json[:detail], "9780140328721"
          end

          test "other hosts under and near that domain are still fetched" do
            %w[https://covers.openlibrary.org/b/id/1-L.jpg https://blog.openlibrary.org/ https://openlibrary.org.example.com/works/OL1W https://notopenlibrary.org/].each do |url|
              PageFetcher::Client.any_instance.expects(:fetch).with(url, timeout_ms: 45_000).returns(page)
              fetch_page({url: url})
              assert_response 200, url
            end
          end

          # Agents were reading our own book pages as evidence for the book they were checking
          # (263 fetches of thegreatestbooks.org in 72 hours, fetcher log 2026-12-29).
          test "our own sites are refused without calling the fetcher, and the refusal names the admin tools" do
            PageFetcher::Client.expects(:new).never
            tools = ::Mcp::Catalog.for(document: :admin, domain: :books).operations.map(&:tool_name)

            %w[https://thegreatestbooks.org/book/a-private-spy https://www.thegreatestbooks.org/ https://new.thegreatestbooks.org/lists/1
              http://dev-new.thegreatestbooks.org/ https://THEGREATESTBOOKS.ORG/authors/1 https://thegreatestmusic.org/albums
              https://www.thegreatest.games/games].each do |url|
              fetch_page({url: url})
              assert_api_response_conform(status: 422, api: :admin)
              assert_includes json[:detail], "does not fetch our own sites", url
              assert_includes json[:detail], "not evidence", url
            end
            named = json[:detail].scan(/\b(?:get|search)_admin_[a-z_]+\b/)
            assert_equal %w[get_admin_author get_admin_book get_admin_list search_admin_authors search_admin_books search_admin_lists],
              named.sort
            assert_empty named - tools
          end

          test "other spellings of our own hosts are refused too" do
            PageFetcher::Client.expects(:new).never

            %w[https://thegreatestbooks.org./book/x https://thegreatestbooks%2Eorg/book/x https://thegreatestbooks。org/book/x].each do |url|
              fetch_page({url: url})
              assert_response 422, url
              assert_includes json[:detail], "does not fetch our own sites", url
            end
          end

          test "hosts that only look like ours are still fetched" do
            %w[https://notthegreatestbooks.org/ https://thegreatestbooks.org.example.com/book/x https://thegreatestbooks.com/].each do |url|
              PageFetcher::Client.any_instance.expects(:fetch).with(url, timeout_ms: 45_000).returns(page)
              fetch_page({url: url})
              assert_response 200, url
            end
          end

          test "a refused own-site fetch is logged without the url" do
            lines = []
            Rails.logger.stubs(:info).with { |message| lines << message.to_s }

            fetch_page({url: "https://thegreatestbooks.org/book/secret-title"})

            line = lines.grep(/event=api_admin_fetch_page/).sole
            assert_includes line, "host=thegreatestbooks.org"
            assert_includes line, "outcome=refused_host status=422"
            assert_not_includes line, "secret-title"
          end

          test "a refused host is logged without the url" do
            lines = []
            Rails.logger.stubs(:info).with { |message| lines << message.to_s }

            fetch_page({url: "https://openlibrary.org/search?q=secret"})

            line = lines.find { |message| message.include?("event=api_admin_fetch_page") }
            assert line, "no fetch_page log line"
            assert_includes line, "host=openlibrary.org"
            assert_includes line, "outcome=refused_host status=422"
            assert_not_includes line, "secret"
          end

          test "the log line has the host and no full URL" do
            PageFetcher::Client.any_instance.stubs(:fetch).returns(page)
            lines = []
            Rails.logger.stubs(:info).with { |message| lines << message.to_s }

            fetch_page({url: "https://example.org/secret/path?token=abc"})

            line = lines.find { |message| message.include?("event=api_admin_fetch_page") }
            assert line, "no fetch_page log line"
            assert_includes line, "host=example.org"
            assert_includes line, "format=simplified"
            assert_includes line, "outcome=ok"
            assert_not_includes line, "secret"
            assert_not_includes line, "token=abc"
          end
        end
      end
    end
  end
end
