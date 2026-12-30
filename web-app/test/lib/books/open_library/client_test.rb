# frozen_string_literal: true

require "test_helper"

module Books
  module OpenLibrary
    class ClientTest < ActiveSupport::TestCase
      BASE_URL = "http://open-library.test:8080"

      def setup
        @config = Books::OpenLibrary::Configuration.new(base_url: BASE_URL)
        @breaker = Books::OpenLibrary::CircuitBreaker.new(
          key: "test:open_library:client",
          failure_threshold: 5,
          cooldown: 60,
          redis: Books::OpenLibrary::FakeRedis.new
        )
        @client = Books::OpenLibrary::Client.new(config: @config, breaker: @breaker)
      end

      # ------------------------------------------------------------- fixtures

      def source_version_hash
        {"source" => "openlibrary", "dump_date" => "2026-07-31", "normalizer_version" => 1,
         "pipeline_version" => 1, "matcher_version" => 2}
      end

      def envelope(data)
        {"source_version" => source_version_hash, "data" => data}
      end

      def work_record_hash(key: "OL468431W", redirected_from: [], title: "The Great Gatsby")
        {
          "key" => {"source" => "openlibrary", "key" => key},
          "redirected_from" => redirected_from.map { |k| {"source" => "openlibrary", "key" => k} },
          "title" => title,
          "subtitle" => nil,
          "description" => "...",
          "authors" => [{"key" => {"source" => "openlibrary", "key" => "OL27349A"}, "name" => "F. Scott Fitzgerald"}],
          "subjects" => ["Fiction"],
          "year_evidence" => {
            "declared_year" => 1925, "min_edition_year" => 1925, "second_min_edition_year" => 1926,
            "modal_edition_year" => 2004, "modal_edition_year_count" => 12, "edition_year_count" => 180,
            "edition_count" => 190
          },
          "popularity" => {"edition_count" => 190, "readinglog_count" => 5000, "ratings_count" => 300, "ratings_avg" => 3.9}
        }
      end

      def edition_record_hash(key: "OL1M")
        {
          "key" => {"source" => "openlibrary", "key" => key},
          "title" => "The Great Gatsby", "subtitle" => nil, "publish_year" => 1925,
          "publish_date_raw" => "1925", "language_code" => "eng", "page_count" => 218,
          "publisher" => "Scribner", "physical_format" => "Hardcover", "edition_name" => nil,
          "series" => [], "isbn13" => ["9780743273565"], "isbn10" => [], "oclc" => [], "lccn" => [], "asin" => [],
          "goodreads" => []
        }
      end

      def author_record_hash(key: "OL27349A")
        {
          "key" => {"source" => "openlibrary", "key" => key},
          "redirected_from" => [],
          "name" => "F. Scott Fitzgerald",
          "alternate_names" => ["Francis Scott Fitzgerald"],
          "birth_year" => 1896,
          "death_year" => 1940
        }
      end

      def shelf_entry_hash(key: "OL468431W")
        {
          "key" => {"source" => "openlibrary", "key" => key},
          "title" => "The Great Gatsby",
          "readinglog_count" => 5000,
          "edition_count" => 190,
          "ratings_count" => 300,
          "declared_year" => 1925
        }
      end

      def identifier_hit_hash(work_key: "OL468431W", redirected_from: [], edition_keys: ["OL1M"])
        {
          "work" => {"source" => "openlibrary", "key" => work_key},
          "redirected_from" => redirected_from.map { |k| {"source" => "openlibrary", "key" => k} },
          "editions" => edition_keys.map { |k| {"source" => "openlibrary", "key" => k} },
          "id_type" => "isbn13",
          "value" => "9780743273565"
        }
      end

      def resolve_response_body(decision_verdict: "accept", decision_key: "OL468431W", second_verdict: "reject", second_record: nil)
        {
          "source_version" => source_version_hash,
          "data" => {
            "decision" => {
              "verdict" => decision_verdict,
              "key" => decision_key ? {"source" => "openlibrary", "key" => decision_key} : nil,
              "score" => (decision_verdict == "abstain") ? nil : 0.98,
              "margin" => 0.4,
              "reason" => "identifier match"
            },
            "guards_tripped" => [],
            "volume_guards_tripped" => [],
            "candidates" => [
              {
                "key" => {"source" => "openlibrary", "key" => "OL468431W"},
                "score" => 0.98,
                "rules" => ["identifier", "author_title_fp"],
                "margin" => 0.4,
                "verdict" => (decision_verdict == "accept") ? "accept" : "abstain",
                "evidence" => {"title_similarity" => {"value" => 1.0, "weight" => 1.0}},
                "conflicts" => [],
                "diff" => [
                  {"field" => "title", "ours" => "The Great Gatsby", "theirs" => "The Great Gatsby", "kind" => "agreement"},
                  {"field" => "description", "ours" => nil, "theirs" => "...", "kind" => "fill"}
                ],
                "record" => work_record_hash
              },
              {
                "key" => {"source" => "openlibrary", "key" => "OL999W"},
                "score" => 0.42,
                "rules" => ["author_title_fp"],
                "margin" => 0.56,
                "verdict" => second_verdict,
                "evidence" => {},
                "conflicts" => [],
                "diff" => [],
                "record" => second_record
              }
            ]
          }
        }
      end

      def stub_get(path, body, query: nil)
        stub = stub_request(:get, "#{BASE_URL}#{path}")
        stub = stub.with(query: query) if query
        stub.to_return(status: 200, body: body.to_json)
      end

      def edition_record(key)
        edition_record_hash(key: key)
      end

      def shelf_record(key)
        shelf_entry_hash(key: key)
      end

      def hit_record(work_key)
        identifier_hit_hash(work_key: work_key)
      end

      # ------------------------------------------------------------------ #work

      test "#work returns a Work built from the enveloped record" do
        stub_request(:get, "#{BASE_URL}/works/OL468431W").to_return(status: 200, body: envelope(work_record_hash).to_json)

        work = @client.work("OL468431W")

        assert_instance_of Books::OpenLibrary::Work, work
        assert_equal "OL468431W", work.key
        assert_equal "openlibrary", work.source
        assert_equal "The Great Gatsby", work.title
        assert_nil work.subtitle
        assert_equal ["OL27349A"], work.author_keys
        assert_equal ["F. Scott Fitzgerald"], work.author_names
        assert_equal ["Fiction"], work.subjects
        assert_equal 1925, work.year_evidence[:declared_year]
        assert_equal 5000, work.popularity[:readinglog_count]
        assert_empty work.redirected_from
        assert_equal 1, work.source_version[:normalizer_version]
      end

      test "#work on a redirected key exposes redirected_from as bare key strings" do
        stub_request(:get, "#{BASE_URL}/works/OL1W").to_return(
          status: 200, body: envelope(work_record_hash(key: "OL468431W", redirected_from: ["OL1W"])).to_json
        )

        work = @client.work("OL1W")

        assert_equal ["OL1W"], work.redirected_from
        assert_equal "OL468431W", work.key
      end

      # -------------------------------------------------------------- #editions

      test "#editions returns an Array of Edition" do
        stub_request(:get, "#{BASE_URL}/works/OL468431W/editions")
          .to_return(status: 200, body: envelope([edition_record_hash]).to_json)

        editions = @client.editions("OL468431W")

        assert_equal 1, editions.size
        edition = editions.first
        assert_instance_of Books::OpenLibrary::Edition, edition
        assert_equal "OL1M", edition.key
        assert_equal "openlibrary", edition.source
        assert_equal ["9780743273565"], edition.isbn13
        assert_equal 1925, edition.publish_year
      end

      # --------------------------------------------------------------- #author

      test "#author returns an Author built from the enveloped record" do
        stub_request(:get, "#{BASE_URL}/authors/OL27349A").to_return(status: 200, body: envelope(author_record_hash).to_json)

        author = @client.author("OL27349A")

        assert_instance_of Books::OpenLibrary::Author, author
        assert_equal "OL27349A", author.key
        assert_equal "openlibrary", author.source
        assert_equal "F. Scott Fitzgerald", author.name
        assert_equal ["Francis Scott Fitzgerald"], author.alternate_names
        assert_equal 1896, author.birth_year
        assert_equal 1940, author.death_year
      end

      # --------------------------------------------------------- #author_works

      test "#author_works passes limit and offset as query params and returns ShelfEntry objects" do
        stub_request(:get, "#{BASE_URL}/authors/OL27349A/works")
          .with(query: {"limit" => "10", "offset" => "20"})
          .to_return(status: 200, body: envelope([shelf_entry_hash]).to_json)

        shelf = @client.author_works("OL27349A", limit: 10, offset: 20)

        assert_equal 1, shelf.size
        entry = shelf.first
        assert_instance_of Books::OpenLibrary::ShelfEntry, entry
        assert_equal "OL468431W", entry.key
        assert_equal 5000, entry.readinglog_count
      end

      test "#author_works defaults limit to 50 and offset to 0" do
        stub_request(:get, "#{BASE_URL}/authors/OL27349A/works")
          .with(query: {"limit" => "50", "offset" => "0"})
          .to_return(status: 200, body: envelope([]).to_json)

        assert_empty @client.author_works("OL27349A")
      end

      # ------------------------------------------------------------ #identifier

      test "#identifier returns an Array even for one hit" do
        stub_request(:get, "#{BASE_URL}/identifiers/isbn13/9780743273565")
          .to_return(status: 200, body: envelope([identifier_hit_hash]).to_json)

        hits = @client.identifier("isbn13", "9780743273565")

        assert_instance_of Array, hits
        assert_equal 1, hits.size
        hit = hits.first
        assert_instance_of Books::OpenLibrary::IdentifierHit, hit
        assert_equal "OL468431W", hit.work_key
        assert_equal "openlibrary", hit.source
        assert_equal ["OL1M"], hit.edition_keys
        assert_empty hit.redirected_from
        assert_equal "isbn13", hit.id_type
        assert_equal "9780743273565", hit.value
      end

      test "#identifier returns its hits whatever shape source_version has" do
        stub_get("/identifiers/isbn13/9780140328721",
          envelope([hit_record("OL45804W")]).merge("source_version" => "2026-11-30"))

        assert_equal ["OL45804W"], @client.identifier("isbn13", "9780140328721").map(&:work_key)
      end

      test "#identifier escapes the value into one path segment" do
        stub_request(:get, "#{BASE_URL}/identifiers/isbn13/Twelfth%20Night%2F2")
          .to_return(status: 200, body: envelope([]).to_json)

        assert_equal [], @client.identifier("isbn13", "Twelfth Night/2")
      end

      test "#identifier with an unsupported type raises ArgumentError before any request" do
        assert_raises(ArgumentError) { @client.identifier("issn", "1234-5678") }

        assert_not_requested :get, "#{BASE_URL}/identifiers/issn/1234-5678"
      end

      # -------------------------------------------------------------- #edition

      test "#edition returns the record with its work, redirects and source version" do
        stub_get("/editions/OL9M", envelope(edition_record("OL1M").merge(
          "work" => {"source" => "openlibrary", "key" => "OL10W"},
          "redirected_from" => [{"source" => "openlibrary", "key" => "OL9M"}]
        )))

        edition = @client.edition("OL9M")

        assert_instance_of Books::OpenLibrary::EditionDetail, edition
        assert_equal ["OL1M", "OL10W", ["OL9M"], "2026-07-31"],
          [edition.key, edition.work_key, edition.redirected_from, edition.source_version[:dump_date]]
        assert_equal ["The Great Gatsby", 1925, ["9780743273565"]], [edition.title, edition.publish_year, edition.isbn13]
      end

      test "#edition has a nil work_key when the service says the work is null" do
        stub_get("/editions/OL3M", envelope(edition_record("OL3M").merge("work" => nil, "redirected_from" => [])))

        assert_nil @client.edition("OL3M").work_key
      end

      # -------------------------------------------------------- #editions_page

      test "#editions_page sends limit, offset and only the filters given" do
        stub_get("/works/OL10W/editions/page", envelope("total" => 41, "editions" => [edition_record("OL1M")]),
          query: {"limit" => "25", "offset" => "50", "language" => "eng"})

        page = @client.editions_page("OL10W", limit: 25, offset: 50, language: "eng")

        assert_instance_of Books::OpenLibrary::Edition, page.records.first
        assert_equal [41, ["OL1M"], "2026-07-31"], [page.total, page.records.map(&:key), page.source_version[:dump_date]]
      end

      test "#editions_page sends the year filter" do
        stub_get("/works/OL10W/editions/page", envelope("total" => 0, "editions" => []),
          query: {"limit" => "25", "offset" => "0", "year" => "1904"})

        assert_equal 0, @client.editions_page("OL10W", limit: 25, offset: 0, year: 1904).total
      end

      # ---------------------------------------------------- #author_works_page

      test "#author_works_page returns shelf entries with the total" do
        stub_get("/authors/OL1A/works/page", envelope("total" => 3, "works" => [shelf_record("OL10W")]),
          query: {"limit" => "25", "offset" => "0"})

        page = @client.author_works_page("OL1A", limit: 25, offset: 0)

        assert_instance_of Books::OpenLibrary::ShelfEntry, page.records.first
        assert_equal [3, ["OL10W"], "2026-07-31"], [page.total, page.records.map(&:key), page.source_version[:dump_date]]
      end

      # ------------------------------------------------------ #identifier_hits

      test "#identifier_hits keeps the source version that #identifier drops" do
        stub_get("/identifiers/isbn13/9780140328721", envelope([hit_record("OL45804W")]))

        hits = @client.identifier_hits("isbn13", "9780140328721")

        assert_equal [1, ["OL45804W"], "2026-07-31"],
          [hits.total, hits.records.map(&:work_key), hits.source_version[:dump_date]]
      end

      test "#identifier_hits escapes the value into one path segment" do
        stub_get("/identifiers/isbn13/Twelfth%20Night%2F2", envelope([]))

        assert_equal 0, @client.identifier_hits("isbn13", "Twelfth Night/2").total
      end

      test "#identifier_hits refuses an unknown type before any request" do
        assert_raises(ArgumentError) { @client.identifier_hits("isbn", "x") }

        assert_not_requested :get, "#{BASE_URL}/identifiers/isbn/x"
      end

      # ----------------------------------------------------------- #works_batch

      test "#works_batch returns a Hash keyed by requested key, mapping a null value to nil" do
        stub_request(:post, "#{BASE_URL}/works/batch")
          .with(body: {keys: ["OL468431W", "OL999W"]}.to_json)
          .to_return(status: 200, body: envelope({"OL468431W" => work_record_hash, "OL999W" => nil}).to_json)

        result = @client.works_batch(["OL468431W", "OL999W"])

        assert_instance_of Books::OpenLibrary::Work, result["OL468431W"]
        assert_nil result["OL999W"]
      end

      test "#works_batch keys the result by the REQUESTED key, even when the record's own key is a redirect target" do
        stub_request(:post, "#{BASE_URL}/works/batch")
          .with(body: {keys: ["OL1W"]}.to_json)
          .to_return(
            status: 200,
            body: envelope({"OL1W" => work_record_hash(key: "OL468431W", redirected_from: ["OL1W"])}).to_json
          )

        result = @client.works_batch(["OL1W"])

        assert_equal ["OL1W"], result.keys
        assert_equal "OL468431W", result["OL1W"].key
      end

      test "#works_batch with 501 keys raises ArgumentError before making a request" do
        keys = Array.new(501) { |i| "OL#{i}W" }

        assert_raises(ArgumentError) { @client.works_batch(keys) }

        assert_not_requested :post, "#{BASE_URL}/works/batch"
      end

      # --------------------------------------------------------- #authors_batch

      test "#authors_batch returns a Hash keyed by requested key, mapping a null value to nil" do
        stub_request(:post, "#{BASE_URL}/authors/batch")
          .with(body: {keys: ["OL27349A", "OL0A"]}.to_json)
          .to_return(status: 200, body: envelope({"OL27349A" => author_record_hash, "OL0A" => nil}).to_json)

        result = @client.authors_batch(["OL27349A", "OL0A"])

        assert_instance_of Books::OpenLibrary::Author, result["OL27349A"]
        assert_nil result["OL0A"]
      end

      test "#authors_batch with 501 keys raises ArgumentError before making a request" do
        keys = Array.new(501) { |i| "OL#{i}A" }

        assert_raises(ArgumentError) { @client.authors_batch(keys) }

        assert_not_requested :post, "#{BASE_URL}/authors/batch"
      end

      # -------------------------------------------------------------- #resolve

      test "#resolve sends exactly the given allow-listed fields, omitting empty optionals" do
        stub_request(:post, "#{BASE_URL}/resolve").to_return(status: 200, body: resolve_response_body.to_json)

        @client.resolve(title: "The Great Gatsby", author_names: ["F. Scott Fitzgerald"], year: 1925, isbn13: ["9780743273565"])

        assert_requested(:post, "#{BASE_URL}/resolve") do |req|
          JSON.parse(req.body) == {
            "title" => "The Great Gatsby",
            "author_names" => ["F. Scott Fitzgerald"],
            "year" => 1925,
            "isbn13" => ["9780743273565"]
          }
        end
      end

      test "#resolve includes every allow-listed optional field when given, and nothing else" do
        stub_request(:post, "#{BASE_URL}/resolve").to_return(status: 200, body: resolve_response_body.to_json)

        @client.resolve(
          title: "The Great Gatsby",
          subtitle: "A Novel",
          author_names: ["F. Scott Fitzgerald"],
          year: 1925,
          isbn13: ["9780743273565"],
          isbn10: ["0743273567"],
          asin: ["B000FC1PJI"],
          goodreads_id: ["4671"],
          existing_ol_key: "OL468431W",
          description: "A novel set in the Jazz Age",
          subjects: ["Fiction"],
          limit: 5
        )

        assert_requested(:post, "#{BASE_URL}/resolve") do |req|
          JSON.parse(req.body) == {
            "title" => "The Great Gatsby",
            "subtitle" => "A Novel",
            "author_names" => ["F. Scott Fitzgerald"],
            "year" => 1925,
            "isbn13" => ["9780743273565"],
            "isbn10" => ["0743273567"],
            "asin" => ["B000FC1PJI"],
            "goodreads_id" => ["4671"],
            "existing_ol_key" => "OL468431W",
            "description" => "A novel set in the Jazz Age",
            "subjects" => ["Fiction"],
            "limit" => 5
          }
        end
      end

      test "#resolve with only an identifier sends title as an empty string" do
        stub_request(:post, "#{BASE_URL}/resolve").to_return(status: 200, body: resolve_response_body.to_json)

        @client.resolve(title: nil, isbn13: ["9780743273565"])

        assert_requested(:post, "#{BASE_URL}/resolve") do |req|
          JSON.parse(req.body) == {"title" => "", "isbn13" => ["9780743273565"]}
        end
      end

      test "#resolve sends the request with config.resolve_timeout" do
        @client.base_client.expects(:post)
          .with("/resolve", anything, timeout: @config.resolve_timeout)
          .returns({success: true, data: resolve_response_body, errors: [], metadata: {}})

        @client.resolve(title: "The Great Gatsby")
      end

      # ------------------------------------------------- #resolve when busy

      def busy_reply
        {status: 503, body: {detail: "busy: 1 resolve(s) already running"}.to_json,
         headers: {"Content-Type" => "application/json", "Retry-After" => "2"}}
      end

      # A clock that only moves when the client sleeps (or a test moves it).
      def waiting_client
        @now = 0.0
        @slept = []
        Books::OpenLibrary::Client.new(
          config: @config, breaker: @breaker,
          clock: -> { @now },
          sleeper: ->(seconds) {
            @slept << seconds
            @now += seconds
          }
        )
      end

      test "#resolve waits out busy replies and returns the resolution" do
        client = waiting_client
        stub_request(:post, "#{BASE_URL}/resolve")
          .to_return(busy_reply, busy_reply, {status: 200, body: resolve_response_body.to_json})

        resolution = client.resolve(title: "The Great Gatsby")

        assert_instance_of Books::OpenLibrary::Resolution, resolution
        assert_requested :post, "#{BASE_URL}/resolve", times: 3
        assert_equal 2, @slept.size
        # Retry-After (2 s) plus up to half again of jitter.
        assert(@slept.all? { |seconds| seconds.between?(2.0, 3.0) }, "slept #{@slept.inspect}")
      end

      test "#resolve gives each retry only the budget that is left" do
        client = waiting_client
        timeouts = []
        busy = Books::OpenLibrary::Exceptions::BusyError.new("busy", 503, nil, retry_after: 2.0)
        client.base_client.define_singleton_method(:post) do |_path, _body, timeout:|
          timeouts << timeout
          raise busy if timeouts.size == 1
          {success: true, data: {}, errors: [], metadata: {}}
        end
        Books::OpenLibrary::Resolution.stubs(:from_response).returns(:resolution)

        client.resolve(title: "The Great Gatsby")

        assert_equal [@config.resolve_timeout, @config.resolve_timeout - @slept.first], timeouts
      end

      test "#resolve gives up once a retry would leave too little of the budget" do
        client = waiting_client
        # The first attempt took 45 s before it was turned away: 15 s is left,
        # less than one resolve needs, so the client does not try again.
        stub_request(:post, "#{BASE_URL}/resolve").to_return do
          @now += 45
          busy_reply
        end

        assert_raises(Books::OpenLibrary::Exceptions::BusyError) { client.resolve(title: "The Great Gatsby") }

        assert_requested :post, "#{BASE_URL}/resolve", times: 1
        assert_empty @slept
      end

      test "#resolve that stays busy stops inside the client's budget and never opens the breaker" do
        client = waiting_client
        stub_request(:post, "#{BASE_URL}/resolve").to_return(busy_reply)

        assert_raises(Books::OpenLibrary::Exceptions::BusyError) { client.resolve(title: "The Great Gatsby") }

        assert_operator @slept.sum, :<=, @config.resolve_timeout - Books::OpenLibrary::Client::RESOLVE_MIN_ATTEMPT
        assert_requested :post, "#{BASE_URL}/resolve", times: @slept.size + 1
        assert_operator @slept.size, :>, 5
        assert_not @breaker.open?
      end

      test "#resolve does not retry a real failure" do
        client = waiting_client
        stub_request(:post, "#{BASE_URL}/resolve").to_return(status: 504, body: {detail: "deadline"}.to_json)

        assert_raises(Books::OpenLibrary::Exceptions::ServerError) { client.resolve(title: "The Great Gatsby") }

        assert_requested :post, "#{BASE_URL}/resolve", times: 1
        assert_empty @slept
      end

      test "#resolve returns a Resolution whose candidates are in the served order, never re-sorted" do
        # Serve the higher-scored candidate SECOND -- the fixture's own order
        # happens to be descending by score, which made the old version of
        # this test pass even if the client silently re-sorted by score.
        body = resolve_response_body
        body["data"]["candidates"] = body["data"]["candidates"].reverse
        stub_request(:post, "#{BASE_URL}/resolve").to_return(status: 200, body: body.to_json)

        resolution = @client.resolve(title: "The Great Gatsby", author_names: ["F. Scott Fitzgerald"], year: 1925)

        assert_instance_of Books::OpenLibrary::Resolution, resolution
        assert_equal ["OL999W", "OL468431W"], resolution.candidates.map(&:work_key)
      end

      test "#resolve exposes decision.reason and resolves #accepted to the matching candidate on accept" do
        stub_request(:post, "#{BASE_URL}/resolve").to_return(status: 200, body: resolve_response_body.to_json)

        resolution = @client.resolve(title: "The Great Gatsby")

        assert resolution.accept?
        assert_equal "identifier match", resolution.decision.reason
        assert_equal "OL468431W", resolution.decision.key
        assert_equal resolution.candidates.first, resolution.accepted
      end

      test "#resolve exposes duplicates and every redirect source as bare key strings" do
        body = resolve_response_body
        body["data"]["decision"]["duplicates"] = [{"source" => "openlibrary", "key" => "OL5W"}]
        body["data"]["decision"]["duplicate_redirect_sources"] = [{"source" => "openlibrary", "key" => "OL6W"}]
        body["data"]["candidates"].first["redirect_sources"] = [{"source" => "openlibrary", "key" => "OL7W"}]
        stub_request(:post, "#{BASE_URL}/resolve").to_return(status: 200, body: body.to_json)

        resolution = @client.resolve(title: "The Great Gatsby")

        assert_equal ["OL5W"], resolution.decision.duplicates
        assert_equal ["OL6W"], resolution.decision.duplicate_redirect_sources
        assert_equal ["OL7W"], resolution.candidates.first.redirect_sources
        assert_equal [], resolution.candidates.last.redirect_sources
      end

      # The Rails app and the service deploy separately: an older service
      # sends none of these fields.
      test "#resolve reads a response without duplicates or redirect sources as empty lists" do
        stub_request(:post, "#{BASE_URL}/resolve").to_return(status: 200, body: resolve_response_body.to_json)

        resolution = @client.resolve(title: "The Great Gatsby")

        assert_equal [], resolution.decision.duplicates
        assert_equal [], resolution.decision.duplicate_redirect_sources
        assert_equal [], resolution.candidates.first.redirect_sources
      end

      test "#resolve exposes a nil Candidate#record when the service sends record: null" do
        stub_request(:post, "#{BASE_URL}/resolve").to_return(status: 200, body: resolve_response_body.to_json)

        resolution = @client.resolve(title: "The Great Gatsby")

        assert_nil resolution.candidates.last.record
      end

      test "#resolve on an abstain decision exposes a nil decision.key and a nil #accepted" do
        stub_request(:post, "#{BASE_URL}/resolve").to_return(
          status: 200,
          body: resolve_response_body(decision_verdict: "abstain", decision_key: nil, second_verdict: "abstain").to_json
        )

        resolution = @client.resolve(title: "The Great Gatsby")

        assert resolution.abstain?
        assert_not resolution.accept?
        assert_nil resolution.decision.key
        assert_nil resolution.accepted
      end

      test "#resolve on a reject decision exposes reject? true and a nil #accepted" do
        stub_request(:post, "#{BASE_URL}/resolve").to_return(
          status: 200,
          body: resolve_response_body(decision_verdict: "reject", decision_key: nil, second_verdict: "reject").to_json
        )

        resolution = @client.resolve(title: "The Great Gatsby")

        assert resolution.reject?
        assert_not resolution.accept?
        assert_nil resolution.accepted
      end

      # --------------------------------------------------------------- #version

      test "#version returns a plain symbol-keyed Hash" do
        stub_request(:get, "#{BASE_URL}/version")
          .to_return(status: 200, body: {"artifact" => "2026-07-31", "pipeline_version" => 1}.to_json)

        version = @client.version

        assert_instance_of Hash, version
        assert_equal "2026-07-31", version[:artifact]
        assert_equal 1, version[:pipeline_version]
      end
    end
  end
end
