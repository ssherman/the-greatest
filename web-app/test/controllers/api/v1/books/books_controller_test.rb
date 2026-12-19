require "test_helper"

module Api
  module V1
    module Books
      class BooksControllerTest < ActionDispatch::IntegrationTest
        RATE_HEADERS = %w[X-RateLimit-Limit X-RateLimit-Remaining X-RateLimit-Reset
          X-RateLimit-Daily-Limit X-RateLimit-Daily-Remaining X-RateLimit-Daily-Reset].freeze

        setup do
          host! "dev-new.thegreatestbooks.org"
          @rc = ranking_configurations(:books_global)
          @war_and_peace = books_books(:war_and_peace)
          @crime = books_books(:crime_and_punishment)
          @mice = books_books(:of_mice_and_men)
          RankedItem.create!(item: @war_and_peace, ranking_configuration: @rc, rank: 1, score: 100)
          RankedItem.create!(item: @crime, ranking_configuration: @rc, rank: 2, score: 90)
          RankedItem.create!(item: @mice, ranking_configuration: @rc, rank: 3, score: 80)
          # Only war_and_peace's fixtures carry a book_authors row -- without these,
          # per_page=1 vs per_page=3 exercise identical (empty) nested author
          # preloads and the N+1 test below can't tell an included association from
          # a dropped one.
          ::Books::BookAuthor.create!(book: @crime, author: books_authors(:king), position: 1, role: 0)
          ::Books::BookAuthor.create!(book: @mice, author: books_authors(:bachman), position: 1, role: 0)
        end

        def json = response.parsed_body.deep_symbolize_keys

        test "show of a provisional book is a 404 problem" do
          @war_and_peace.update!(provisional: true)

          get "/api/v1/books/#{@war_and_peace.slug}", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 404)

          assert_response :not_found
        end

        test "a header named like the dispatch keys does not authenticate" do
          get "/api/v1/books", headers: {"The-Greatest-Api-Principal" => "1", "The-Greatest-Api-Dispatched" => "true"}

          assert_response :unauthorized
          assert_equal "unauthenticated", json[:code]
        end

        test "a dispatched request is not counted against the rate limit" do
          principal = Services::Api::Authenticator.call(
            ActionDispatch::Request.new(Rack::MockRequest.env_for("/", "HTTP_AUTHORIZATION" => "Bearer #{ApiTokenSecrets::MEMBER}"))
          ).data
          env = Rack::MockRequest.env_for("https://dev-new.thegreatestbooks.org/api/v1/books")
          ::Api::DispatchedRequest.mark(env, principal)
          Services::Api::RateLimiter.expects(:hit).never

          status, = Rails.application.routes.call(env)

          assert_equal 200, status
        end

        # --- index ---------------------------------------------------------------

        test "index lists ranked books best first with meta and links" do
          get "/api/v1/books", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_response :success
          assert_equal "application/json; charset=utf-8", response.content_type
          assert_equal %w[war-and-peace crime-and-punishment of-mice-and-men], json[:data].map { |b| b[:slug] }
          assert_equal [1, 2, 3], json[:data].map { |b| b[:rank] }
          assert_equal [100.0, 90.0, 80.0], json[:data].map { |b| b[:score] }
          assert_equal({page: 1, per_page: 50, total_count: 3, total_pages: 1}, json[:meta])
          assert_equal "https://dev-new.thegreatestbooks.org/api/v1/books?page=1&per_page=50", json[:links][:self]
          assert_nil json[:links][:next]
        end

        test "index excludes unranked books" do
          get "/api/v1/books", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          refute_includes json[:data].map { |b| b[:slug] }, books_books(:got).slug
        end

        test "index paginates" do
          get "/api/v1/books?page=2&per_page=2", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_response :success
          assert_equal ["of-mice-and-men"], json[:data].map { |b| b[:slug] }
          assert_equal({page: 2, per_page: 2, total_count: 3, total_pages: 2}, json[:meta])
          assert_equal "https://dev-new.thegreatestbooks.org/api/v1/books?page=1&per_page=2", json[:links][:prev]
          assert_nil json[:links][:next]
        end

        test "a page past the end is an empty 200" do
          get "/api/v1/books?page=9", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_response :success
          assert_equal [], json[:data]
          assert_equal 3, json[:meta][:total_count]
        end

        test "invalid pagination parameters are a 400 problem" do
          {
            "page=0" => /page/, "page=abc" => /page/, "per_page=101" => /per_page/, "per_page=0" => /per_page/,
            "page=#{2**31}" => /page/, "page=5_0" => /page/
          }.each do |query, detail|
            get "/api/v1/books?#{query}", headers: bearer(ApiTokenSecrets::MEMBER)
            assert_api_response_conform(status: 400)

            assert_response :bad_request, query
            assert_equal "application/problem+json; charset=utf-8", response.content_type
            assert_equal "invalid_parameter", json[:code]
            assert_match detail, json[:detail]
          end
        end

        test "a page at the ceiling is an empty 200, not a 500" do
          get "/api/v1/books?page=#{2**31 - 1}", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_response :success
          assert_equal [], json[:data]
        end

        test "index with no primary ranking configuration is an empty 200" do
          ::Books::RankingConfiguration.stubs(:default_primary).returns(nil)

          get "/api/v1/books", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_response :success
          assert_equal [], json[:data]
          assert_equal 0, json[:meta][:total_count]
        end

        test "index does not N+1 on authors or covers" do
          get "/api/v1/books?per_page=1", headers: bearer(ApiTokenSecrets::MEMBER) # warm-up: last_used_at write, schema
          one = capture_sql { get "/api/v1/books?per_page=1", headers: bearer(ApiTokenSecrets::MEMBER) }
          three = capture_sql { get "/api/v1/books?per_page=3", headers: bearer(ApiTokenSecrets::MEMBER) }

          assert_equal one.size, three.size, "query count grew with page size:\n#{three.join("\n")}"
        end

        # --- nested under a ranking configuration --------------------------------

        test "the nested index on the primary returns the same rows with nested links" do
          get "/api/v1/ranking_configurations/#{@rc.id}/books", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_response :success
          assert_equal %w[war-and-peace crime-and-punishment of-mice-and-men], json[:data].map { |b| b[:slug] }
          assert_equal [1, 2, 3], json[:data].map { |b| b[:rank] }
          assert_equal "https://dev-new.thegreatestbooks.org/api/v1/ranking_configurations/#{@rc.id}/books?page=1&per_page=50", json[:links][:self]
          assert_equal "https://dev-new.thegreatestbooks.org/api/v1/ranking_configurations/#{@rc.id}/books?page=1&per_page=50", json[:links][:first]
        end

        test "the nested index reads the named configuration, and rank is relative to it" do
          year = ranking_configurations(:books_year_2025)
          RankedItem.create!(item: @mice, ranking_configuration: year, rank: 1, score: 100)
          RankedItem.create!(item: @war_and_peace, ranking_configuration: year, rank: 2, score: 90)
          make_year_ranking_public(year)

          get "/api/v1/ranking_configurations/#{year.id}/books", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_equal %w[of-mice-and-men war-and-peace], json[:data].map { |b| b[:slug] }
          assert_equal [1, 2], json[:data].map { |b| b[:rank] }
          assert_equal [100.0, 90.0], json[:data].map { |b| b[:score] }, "the year configuration's scores, not the primary's"
          assert_equal 2, json[:meta][:total_count]
        end

        test "the nested index paginates with nested links" do
          get "/api/v1/ranking_configurations/#{@rc.id}/books?page=2&per_page=2", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_equal ["of-mice-and-men"], json[:data].map { |b| b[:slug] }
          assert_equal "https://dev-new.thegreatestbooks.org/api/v1/ranking_configurations/#{@rc.id}/books?page=1&per_page=2", json[:links][:prev]
        end

        test "the nested index never serves another medium's, archived or author configuration" do
          archived = ranking_configurations(:books_inherited)
          archived.update!(archived: true)

          [archived, ranking_configurations(:music_albums_user_shared),
            ranking_configurations(:books_authors_global)].each do |configuration|
            get "/api/v1/ranking_configurations/#{configuration.id}/books", headers: bearer(ApiTokenSecrets::MEMBER)
            assert_api_conform(status: 404)

            assert_response :not_found, configuration.name
            assert_equal "not_found", json[:code]
          end
        end

        test "a missing parent is a 404 even when the page is also bad" do
          get "/api/v1/ranking_configurations/999999999/books?page=0", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_response_conform(status: 404)

          assert_response :not_found
          assert_equal "not_found", json[:code]
          assert_equal "No ranking configuration at that address", json[:detail]
        end

        test "a non-numeric configuration id is a routing 404" do
          get "/api/v1/ranking_configurations/primary/books", headers: bearer(ApiTokenSecrets::MEMBER)

          assert_response :not_found
        end

        test "the bare index still reads the primary and links to itself" do
          get "/api/v1/books", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_equal "https://dev-new.thegreatestbooks.org/api/v1/books?page=1&per_page=50", json[:links][:self]
        end

        test "the bare index ignores a ranking_configuration_id query parameter" do
          year = ranking_configurations(:books_year_2025)
          RankedItem.create!(item: @mice, ranking_configuration: year, rank: 1, score: 100)

          get "/api/v1/books?ranking_configuration_id=#{year.id}", headers: bearer(ApiTokenSecrets::MEMBER)
          # Response-only: the parameter is deliberately undocumented, and
          # request validation would reject it -- which is the point.
          assert_api_response_conform(status: 200)

          assert_equal %w[war-and-peace crime-and-punishment of-mice-and-men], json[:data].map { |b| b[:slug] }
          assert_equal "https://dev-new.thegreatestbooks.org/api/v1/books?page=1&per_page=50", json[:links][:self]
        end

        # --- filters -------------------------------------------------------------

        # The fixtures' ranked set above is war_and_peace (1869, French, novels),
        # crime_and_punishment (1866, novels) and of_mice_and_men (1937, Japanese).
        # got (1996, French, novels) joins at rank 4 for the filter tests only.
        def rank_got
          RankedItem.create!(item: books_books(:got), ranking_configuration: @rc, rank: 4, score: 70)
        end

        def rank_clash
          RankedItem.create!(item: books_books(:clash), ranking_configuration: @rc, rank: 5, score: 60)
        end

        def slugs = json[:data].map { |b| b[:slug] }

        test "country_id keeps only that country's books, in rank order, and echoes the filter" do
          rank_got

          get "/api/v1/books?country_id=french", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_equal %w[war-and-peace a-game-of-thrones], slugs
          assert_equal [1, 4], json[:data].map { |b| b[:rank] }
          assert_equal 2, json[:meta][:total_count]
          assert_equal({country_id: "french"}, json[:meta][:filters])
          assert_includes json[:links][:self], "country_id=french"
        end

        test "published_start and published_end bound the first publication year" do
          rank_got

          get "/api/v1/books?published_start=1800&published_end=1899", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_equal %w[war-and-peace crime-and-punishment], slugs
          assert_equal({published_start: 1800, published_end: 1899}, json[:meta][:filters])
        end

        test "year keeps only books first published that year" do
          get "/api/v1/books?year=1869", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_equal %w[war-and-peace], slugs
          assert_equal({year: 1869}, json[:meta][:filters])
        end

        test "category_id alone keeps only books carrying the category" do
          rank_got

          get "/api/v1/books?category_id=novels", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          # of_mice_and_men is ranked but not in novels.
          assert_equal %w[war-and-peace crime-and-punishment a-game-of-thrones], slugs
          assert_equal({category_id: "novels"}, json[:meta][:filters])
        end

        test "category_id and country_id together give the intersection" do
          rank_got
          rank_clash

          # classics alone is war_and_peace + clash; french alone is war_and_peace + got.
          get "/api/v1/books?category_id=classics", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_equal %w[war-and-peace a-clash-of-kings], slugs

          get "/api/v1/books?country_id=french", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_equal %w[war-and-peace a-game-of-thrones], slugs

          get "/api/v1/books?category_id=classics&country_id=french", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_equal %w[war-and-peace], slugs
          assert_equal({category_id: "classics", country_id: "french"}, json[:meta][:filters])
        end

        test "a collection filters the ranked list" do
          get "/api/v1/books?collection=western", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_equal({collection: "western"}, json[:meta][:filters])
          refute_includes slugs, "of-mice-and-men"
        end

        test "the nested index filters the named configuration and keeps its links nested" do
          rank_got

          get "/api/v1/ranking_configurations/#{@rc.id}/books?country_id=french", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_equal %w[war-and-peace a-game-of-thrones], slugs
          assert_equal({country_id: "french"}, json[:meta][:filters])
          assert_includes json[:links][:self], "/api/v1/ranking_configurations/#{@rc.id}/books?"
          assert_includes json[:links][:self], "country_id=french"
        end

        test "an unfiltered index has no filters key in meta" do
          get "/api/v1/books", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          refute json[:meta].key?(:filters)
        end

        test "links.next carries the filters and leads to the next page of the same filtered list" do
          rank_got

          get "/api/v1/books?per_page=1&country_id=french", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_equal %w[war-and-peace], slugs
          assert_includes json[:links][:next], "country_id=french"

          get json[:links][:next], headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_equal %w[a-game-of-thrones], slugs
          assert_equal({country_id: "french"}, json[:meta][:filters])
        end

        test "an unknown country slug is a 404 naming it" do
          get "/api/v1/books?country_id=atlantis", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 404)

          assert_equal "not_found", json[:code]
          assert_includes json[:detail], "atlantis"
        end

        test "conflicting or invalid filters are a 400 invalid_parameter" do
          ["year=1869&published_start=1800", "collection=martians", "country_id=french&collection=women"].each do |query|
            get "/api/v1/books?#{query}", headers: bearer(ApiTokenSecrets::MEMBER)
            assert_api_response_conform(status: 400)

            assert_response :bad_request, query
            assert_equal "invalid_parameter", json[:code], query
          end
        end

        test "the documented collection enum matches the registry" do
          documented = ::Api::OpenapiDocument.raw.dig("components", "parameters", "collection", "schema", "enum")

          assert_equal ::Books::CollectionsRegistry.all.map(&:slug).sort, documented.sort
        end

        # --- show ----------------------------------------------------------------

        test "show renders the full book" do
          get "/api/v1/books/#{@war_and_peace.slug}", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_response :success
          assert_equal "war-and-peace", json[:data][:slug]
          assert_equal 1, json[:data][:rank]
          assert_equal 100.0, json[:data][:score]
          assert_kind_of Float, json[:data][:score]
          assert json[:data].key?(:description)
          assert json[:data].key?(:categories)
          assert_equal "https://dev-new.thegreatestbooks.org/book/war-and-peace", json[:data][:url]
        end

        test "show of an unranked book has a null rank" do
          get "/api/v1/books/#{books_books(:got).slug}", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_response :success
          assert_nil json[:data][:rank]
          assert json[:data].key?(:score)
          assert_nil json[:data][:score]
        end

        test "show of a book whose ranked item has a null rank has a null score too" do
          RankedItem.where(item: books_books(:got)).delete_all
          RankedItem.create!(item: books_books(:got), ranking_configuration: @rc, rank: nil, score: 40)

          get "/api/v1/books/#{books_books(:got).slug}", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_nil json[:data][:rank]
          assert json[:data].key?(:score)
          assert_nil json[:data][:score]
        end

        # --- show, nested under a ranking configuration ----------------------------

        test "nested show carries that configuration's rank" do
          year = ranking_configurations(:books_year_2025)
          RankedItem.create!(item: @war_and_peace, ranking_configuration: year, rank: 7, score: 90)
          make_year_ranking_public(year)

          get "/api/v1/ranking_configurations/#{year.id}/books/#{@war_and_peace.slug}", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_equal "war-and-peace", json[:data][:slug]
          assert_equal 7, json[:data][:rank], "the year configuration's rank, not the primary's 1"
          assert_equal 90.0, json[:data][:score], "the year configuration's score, not the primary's 100"
          assert json[:data].key?(:description), "still the full shape"
        end

        test "nested show of a book unranked there has rank null" do
          year = ranking_configurations(:books_year_2025)
          RankedItem.create!(item: @mice, ranking_configuration: year, rank: 1, score: 10)
          make_year_ranking_public(year)

          get "/api/v1/ranking_configurations/#{year.id}/books/#{@war_and_peace.slug}", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert json[:data].key?(:rank)
          assert_nil json[:data][:rank], "ranked 1 on the primary but not here: no fallback to the primary"
          assert json[:data].key?(:score)
          assert_nil json[:data][:score]
        end

        test "the primary's id nested gives the same rank as the bare show" do
          get "/api/v1/books/#{@crime.slug}", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)
          bare = json[:data]

          get "/api/v1/ranking_configurations/#{@rc.id}/books/#{@crime.slug}", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          assert_equal 2, bare[:rank]
          assert_equal bare, json[:data]
        end

        test "an archived, other-medium or unknown configuration is a 404, even for a known book" do
          archived = ranking_configurations(:books_inherited)
          archived.update!(archived: true)

          [archived.id, ranking_configurations(:music_albums_user_shared).id,
            ranking_configurations(:books_authors_global).id, 999_999_999].each do |id|
            get "/api/v1/ranking_configurations/#{id}/books/#{@war_and_peace.slug}", headers: bearer(ApiTokenSecrets::MEMBER)
            assert_api_conform(status: 404)

            assert_response :not_found, id
            assert_equal "No ranking configuration at that address", json[:detail], id
          end
        end

        test "nested show of an unknown or provisional book is a 404" do
          get "/api/v1/ranking_configurations/#{@rc.id}/books/no-such-book", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 404)
          assert_equal "No book at that address", json[:detail]

          @crime.update!(provisional: true)
          get "/api/v1/ranking_configurations/#{@rc.id}/books/#{@crime.slug}", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 404)
        end

        test "a bad configuration beats an unknown book" do
          get "/api/v1/ranking_configurations/999999999/books/no-such-book", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 404)

          assert_equal "No ranking configuration at that address", json[:detail]
        end

        test "show of an unknown slug is a 404 problem" do
          get "/api/v1/books/no-such-book", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 404)

          assert_response :not_found
          assert_equal "application/problem+json; charset=utf-8", response.content_type
          assert_equal "not_found", json[:code]
          assert_equal "No book at that address", json[:detail]
        end

        test "show does not fall back to a primary-key lookup" do
          get "/api/v1/books/#{@war_and_peace.id}", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 404)

          assert_response :not_found
        end

        test "a non-JSON format is a routing 404" do
          get "/api/v1/books.xml", headers: bearer(ApiTokenSecrets::MEMBER)

          assert_response :not_found
        end

        test "this route only exists on the books host" do
          host! "dev.thegreatestmusic.org"

          get "/api/v1/books", headers: bearer(ApiTokenSecrets::MEMBER)

          assert_response :not_found
        end

        # --- authentication ------------------------------------------------------

        test "no token is a 401 with a bare Bearer challenge" do
          get "/api/v1/books"
          assert_api_conform(status: 401)

          assert_response :unauthorized
          assert_equal "Bearer", response.headers["WWW-Authenticate"]
          assert_equal "application/problem+json; charset=utf-8", response.content_type
          assert_equal "unauthenticated", json[:code]
          assert_equal 401, json[:status]
        end

        test "an OAuth token is a 401 invalid_token on REST, with the unchanged challenge" do
          secret, = issue_oauth_token(oauth_connections(:member_mcp))

          get "/api/v1/books", headers: bearer(secret)

          assert_response :unauthorized
          assert_equal %(Bearer error="invalid_token"), response.headers["WWW-Authenticate"]
          assert_equal "invalid_token", json[:code]
        end

        test "a token in a query parameter is not honoured -- still a 401" do
          get "/api/v1/books?access_token=#{ApiTokenSecrets::MEMBER}"
          # Response-only: access_token is deliberately an undocumented query
          # parameter -- request validation raises UnknownQueryParameterError
          # on exactly the input this test exists to send.
          assert_api_response_conform(status: 401)

          assert_response :unauthorized
        end

        test "an unknown token is a 401 invalid_token" do
          get "/api/v1/books", headers: bearer("tg_#{"z" * 40}")
          assert_api_conform(status: 401)

          assert_response :unauthorized
          assert_equal %(Bearer error="invalid_token"), response.headers["WWW-Authenticate"]
          assert_equal "invalid_token", json[:code]
        end

        test "an expired token is a 401 invalid_token" do
          get "/api/v1/books", headers: bearer(ApiTokenSecrets::EXPIRED)
          assert_api_conform(status: 401)

          assert_response :unauthorized
          assert_equal "invalid_token", json[:code]
        end

        test "a session cookie without a bearer token is still a 401" do
          sign_in_as(users(:regular_user), stub_auth: true)

          get "/api/v1/books"
          assert_api_conform(status: 401)

          assert_response :unauthorized
        end

        test "a non-member's token is a 403 membership_required with no challenge" do
          get "/api/v1/books", headers: bearer(ApiTokenSecrets::NON_MEMBER)
          assert_api_conform(status: 403)

          assert_response :forbidden
          assert_nil response.headers["WWW-Authenticate"]
          assert_equal "membership_required", json[:code]
          assert response.headers["X-RateLimit-Limit"].present?
          assert response.headers["X-RateLimit-Remaining"].present?
          assert response.headers["X-RateLimit-Reset"].present?
          assert_nil response.headers["X-RateLimit-Daily-Limit"]
        end

        test "a service account needs no membership and gets the system limits" do
          get "/api/v1/books", headers: bearer(ApiTokenSecrets::SERVICE)
          assert_api_conform(status: 200)

          assert_response :success
          assert_equal Rails.application.config.x.api.rate_limits[:system][:per_minute].to_s, response.headers["X-RateLimit-Limit"]
        end

        # --- scopes --------------------------------------------------------------

        test "a token without books:read is a 403 insufficient_scope with a scope challenge" do
          get "/api/v1/books", headers: bearer(ApiTokenSecrets::MUSIC_ONLY)
          assert_api_conform(status: 403)

          assert_response :forbidden
          assert_equal %(Bearer error="insufficient_scope", scope="books:read"), response.headers["WWW-Authenticate"]
          assert_equal "insufficient_scope", json[:code]
          RATE_HEADERS.each { |name| assert response.headers[name].present?, name }
        end

        # --- rate limiting -------------------------------------------------------

        test "every authenticated response carries the six rate-limit headers" do
          get "/api/v1/books", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 200)

          RATE_HEADERS.each { |name| assert_match(/\A\d+\z/, response.headers[name].to_s, name) }
          limits = Rails.application.config.x.api.rate_limits[:member]
          assert_equal limits[:per_minute].to_s, response.headers["X-RateLimit-Limit"]
          assert_equal (limits[:per_minute] - 1).to_s, response.headers["X-RateLimit-Remaining"]
          assert_equal limits[:per_day].to_s, response.headers["X-RateLimit-Daily-Limit"]
        end

        test "error responses after authentication carry the headers too" do
          get "/api/v1/books/no-such-book", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 404)

          assert_response :not_found
          RATE_HEADERS.each { |name| assert response.headers[name].present?, name }
        end

        test "a 401 carries only the minute triple, describing the IP window" do
          get "/api/v1/books"
          assert_api_conform(status: 401)

          assert_equal Rails.application.config.x.api.unauthenticated_per_minute.to_s, response.headers["X-RateLimit-Limit"]
          assert response.headers["X-RateLimit-Remaining"].present?
          assert response.headers["X-RateLimit-Reset"].present?
          assert_nil response.headers["X-RateLimit-Daily-Limit"]
        end

        test "exceeding a window is a 429 with Retry-After and the headers" do
          reset_at = 30.seconds.from_now
          minute = Services::Api::RateLimiter::Window.new(limit: 60, remaining: 0, reset_at: reset_at, exceeded: true)
          day = Services::Api::RateLimiter::Window.new(limit: 5000, remaining: 100, reset_at: 1.day.from_now, exceeded: false)
          Services::Api::RateLimiter.stubs(:hit).returns(Services::Api::RateLimiter::Verdict.new(minute: minute, day: day))

          get "/api/v1/books", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_api_conform(status: 429)

          assert_response :too_many_requests
          assert_match(/\A\d+\z/, response.headers["Retry-After"])
          assert_equal "0", response.headers["X-RateLimit-Remaining"]
          assert_equal "rate_limited", json[:code]
          assert_match(/Per-minute limit of 60/, json[:detail])
        end

        test "too many unauthenticated requests from one address is a 429 before any lookup" do
          # RateLimiter keys the IP window on the calendar minute -- without freeze_time
          # a boundary rolling between the warm-up loop and the guarded request below
          # would hand the guarded request a fresh window and turn the 429 into a 401.
          freeze_time do
            limit = Rails.application.config.x.api.unauthenticated_per_minute
            # A well-formed but unknown token, not a bare request: a blank
            # Authorization header never reaches Services::Api::Tokens.authenticate's DB lookup
            # regardless of ordering, so it can't tell a correctly-ordered peek
            # (skip the lookup once over the limit) from a regression that runs
            # the lookup first and checks the limit after.
            headers = bearer("tg_#{"z" * 40}")
            visitor = {"REMOTE_ADDR" => "203.0.113.7"}
            limit.times { get "/api/v1/books", headers: headers, env: visitor }

            assert_no_queries do
              get "/api/v1/books", headers: headers, env: visitor
            end
            assert_api_conform(status: 429)

            assert_response :too_many_requests
            assert_equal "rate_limited", json[:code]
            assert response.headers["Retry-After"].present?

            get "/api/v1/books", headers: headers, env: {"REMOTE_ADDR" => "203.0.113.8"}
            assert_response :unauthorized
          end
        end

        # A connector range's window is one counter shared by every claude.ai user,
        # so exhausting it must not lock out the callers who hold a valid token.
        test "with a connector range's window exhausted a valid token still gets through and junk is a 429" do
          freeze_time do
            connector = {"REMOTE_ADDR" => "160.79.104.9"}
            limit = Rails.application.config.x.api.connector_range_per_minute.fetch(:unauthenticated)
            (limit + 1).times { Services::Api::RateLimiter.hit_unauthenticated("160.79.104.9") }

            get "/api/v1/books", headers: bearer(ApiTokenSecrets::MEMBER), env: connector
            assert_response :success

            get "/api/v1/books", headers: bearer("tg_#{"z" * 40}"), env: connector
            assert_response :too_many_requests
            assert_equal "rate_limited", json[:code]
            assert response.headers["Retry-After"].present?
            assert_equal "0", response.headers["X-RateLimit-Remaining"]
          end
        end

        test "a junk token from a connector range under its limit is a 401, not a 429" do
          get "/api/v1/books", headers: bearer("tg_#{"z" * 40}"), env: {"REMOTE_ADDR" => "160.79.104.9"}

          assert_response :unauthorized
        end

        # --- caching -------------------------------------------------------------

        test "responses are never cacheable by a shared cache" do
          get "/api/v1/books", headers: bearer(ApiTokenSecrets::MEMBER)
          assert_includes response.headers["Cache-Control"], "no-store"
          assert_includes response.headers["Cache-Control"], "private"

          get "/api/v1/books"
          assert_includes response.headers["Cache-Control"], "no-store"
          assert_includes response.headers["Cache-Control"], "private"
        end
      end
    end
  end
end
