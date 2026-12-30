require "test_helper"

module Api
  module V1
    module Admin
      module Books
        # GET /api/v1/admin/open_library/*. The data service is always stubbed.
        class OpenLibraryLookupsControllerTest < ActionDispatch::IntegrationTest
          AdminLookup = ::Books::OpenLibrary::AdminLookup
          Exceptions = ::Books::OpenLibrary::Exceptions
          Listing = ::Books::OpenLibrary::Listing

          READ = ApiTokenSecrets::ADMIN_READ
          MEMBER = ApiTokenSecrets::MEMBER
          VERSION = {source: "openlibrary", dump_date: "2026-11-30", normalizer_version: 1, pipeline_version: 1}.freeze

          setup { host! "dev-new.thegreatestbooks.org" }

          def json = response.parsed_body.deep_symbolize_keys

          def get_record(ref)
            get "/api/v1/admin/open_library/record", params: {ref: ref}, headers: bearer(READ)
          end

          def work_value
            ::Books::OpenLibrary::Work.new(key: "OL45804W", source: "openlibrary", title: "Fantastic Mr Fox", subtitle: nil,
              description: "A fox.", author_keys: ["OL23919A"], author_names: ["Roald Dahl"], subjects: ["Foxes"],
              year_evidence: {declared_year: 1970, min_edition_year: 1970, second_min_edition_year: nil,
                              modal_edition_year: 1988, modal_edition_year_count: 4, edition_year_count: 40, edition_count: 42},
              popularity: {edition_count: 42, readinglog_count: 900, ratings_count: 80, ratings_avg: 4.1},
              redirected_from: ["OL999W"], source_version: VERSION)
          end

          def edition_value(work_key:)
            ::Books::OpenLibrary::EditionDetail.new(key: "OL7353617M", source: "openlibrary", title: "Fantastic Mr. Fox",
              subtitle: nil, publish_year: 1988, publish_date_raw: "October 1, 1988", language_code: "eng", page_count: 96,
              publisher: "Puffin", physical_format: "Paperback", edition_name: nil, series: [], isbn13: ["9780140328721"],
              isbn10: ["0140328726"], oclc: [], lccn: [], asin: [], goodreads: ["1507552"], work_key: work_key,
              redirected_from: [], source_version: VERSION)
          end

          def author_value
            ::Books::OpenLibrary::Author.new(key: "OL23919A", source: "openlibrary", name: "Roald Dahl",
              alternate_names: ["R. Dahl"], birth_year: 1916, death_year: 1990, redirected_from: [], source_version: VERSION)
          end

          def listed_edition_value
            ::Books::OpenLibrary::Edition.from_record({"key" => {"key" => "OL7353617M", "source" => "openlibrary"},
              "title" => "The Time Machine", "publish_year" => 1895, "language_code" => "eng", "isbn13" => ["9780140328721"]})
          end

          def shelf_value
            ::Books::OpenLibrary::ShelfEntry.new(key: "OL45804W", source: "openlibrary", title: "Fantastic Mr Fox",
              readinglog_count: 900, edition_count: 42, ratings_count: 80, declared_year: 1970)
          end

          def hit_value
            ::Books::OpenLibrary::IdentifierHit.from_record({"work" => {"key" => "OL45804W", "source" => "openlibrary"},
              "redirected_from" => [{"key" => "OL999W"}], "editions" => [{"key" => "OL7353617M"}],
              "id_type" => "isbn13", "value" => "9780140328721"})
          end

          def find_identifier(params)
            get "/api/v1/admin/open_library/identifier", params: params, headers: bearer(READ)
          end

          test "a work key answers with the work, its url and the dump date" do
            AdminLookup.any_instance.expects(:work).with("OL45804W").returns(work_value)

            get_record("OL45804W")

            assert_api_response_conform(status: 200, api: :admin)
            assert_equal ["work", "OL45804W", "https://openlibrary.org/works/OL45804W", "2026-11-30"],
              [json[:data][:type], json[:data][:key], json[:data][:url], json[:meta][:source_version]]
            assert_equal "https://openlibrary.org/authors/OL23919A", json[:data][:authors].first[:url]
          end

          test "an edition URL answers with the edition and its work" do
            AdminLookup.any_instance.expects(:edition).with("OL7353617M").returns(edition_value(work_key: "OL45804W"))

            get_record("https://openlibrary.org/books/OL7353617M/Fantastic_Mr._Fox")

            assert_api_response_conform(status: 200, api: :admin)
            assert_equal ["edition", {key: "OL45804W", url: "https://openlibrary.org/works/OL45804W"}],
              [json[:data][:type], json[:data][:work]]
            assert_equal "https://openlibrary.org/books/OL7353617M", json[:data][:url]
            assert_equal "2026-11-30", json[:meta][:source_version]
          end

          test "an edition with no work answers with a null work" do
            AdminLookup.any_instance.stubs(:edition).returns(edition_value(work_key: nil))

            get_record("OL7353617M")

            assert_api_response_conform(status: 200, api: :admin)
            assert_nil json[:data][:work]
          end

          test "an author key answers with the author" do
            AdminLookup.any_instance.expects(:author).with("OL23919A").returns(author_value)

            get_record("ol23919a")

            assert_api_response_conform(status: 200, api: :admin)
            assert_equal ["author", "https://openlibrary.org/authors/OL23919A"], [json[:data][:type], json[:data][:url]]
            assert_equal "2026-11-30", json[:meta][:source_version]
          end

          test "a missing ref is a 400 and nothing is asked of the service" do
            AdminLookup.any_instance.expects(:work).never

            get "/api/v1/admin/open_library/record", headers: bearer(READ)

            assert_api_response_conform(status: 400, api: :admin)
          end

          test "a ref that is not a work, edition or author is a 422" do
            AdminLookup.expects(:new).never

            ["War and Peace", "https://example.org/x", "/works/OL1M"].each do |ref|
              get_record(ref)

              assert_api_response_conform(status: 422, api: :admin)
            end
          end

          test "an isbn URL is a 422 that names find_open_library_by_identifier" do
            AdminLookup.expects(:new).never

            get_record("https://openlibrary.org/isbn/9780140328721")

            assert_api_response_conform(status: 422, api: :admin)
            assert_includes json[:detail], "find_open_library_by_identifier"
          end

          test "a record the service does not have is a 404" do
            AdminLookup.any_instance.stubs(:work).raises(Exceptions::NotFoundError.new("Not found", 404, '{"detail":"unknown work: OL1W"}'))

            get_record("OL1W")

            assert_api_response_conform(status: 404, api: :admin)
            assert_includes json[:detail], "your own web search"
          end

          test "a value the service rejects is a 422 with the service's detail" do
            AdminLookup.any_instance.stubs(:work).raises(Exceptions::ClientError.new("Client error: 422", 422, '{"detail":"not a usable key"}'))

            get_record("OL1W")

            assert_api_response_conform(status: 422, api: :admin)
            assert_equal "not a usable key", json[:detail]
          end

          test "a rejection whose detail is not a sentence is still a 422" do
            ['{"detail":[{"loc":["path"]}]}', "<html>", nil].each do |body|
              AdminLookup.any_instance.stubs(:work).raises(Exceptions::ClientError.new("Client error: 422", 422, body))

              get_record("OL1W")

              assert_api_response_conform(status: 422, api: :admin)
            end
          end

          test "every way the service can fail is a 503, never a 404 or a 500" do
            [Exceptions::RouteMissingError.new("x", 404, nil), Exceptions::TimeoutError.new("t"),
              Exceptions::NetworkError.new("n"), Exceptions::ServerError.new("s", 500, nil),
              Exceptions::BusyError.new("b", 503, nil), Exceptions::ClientError.new("c", 403, nil),
              Exceptions::HttpError.new("h", 302, nil), Exceptions::ConfigurationError.new("no url"),
              Exceptions::CircuitOpenError.new("open"), Exceptions::ParseError.new("p", "<html>")].each do |error|
              AdminLookup.any_instance.stubs(:work).raises(error)

              get_record("OL1W")

              assert_api_response_conform(status: 503, api: :admin)
              assert_includes json[:detail], "says nothing about whether the record exists"
              assert_includes json[:detail], "your own web search"
            end
          end

          test "each call writes one log line with the operation, kind and outcome" do
            AdminLookup.any_instance.stubs(:work).returns(work_value)
            AdminLookup.any_instance.stubs(:author).raises(Exceptions::TimeoutError.new("t"))
            lines = []
            Rails.logger.stubs(:info).with { |line| lines << line.to_s }

            ["OL45804W", "OL23919A", "War and Peace"].each { |ref| get_record(ref) }

            assert_equal ["op=record kind=work outcome=ok status=200",
              "op=record kind=author outcome=unavailable status=503 error=TimeoutError",
              "op=record kind=- outcome=invalid status=422"],
              lines.grep(/event=api_admin_open_library /).map { |line| line[/op=.*/] }
          end

          test "a 400 writes its log line too" do
            lines = []
            Rails.logger.stubs(:info).with { |line| lines << line.to_s }

            get "/api/v1/admin/open_library/record", headers: bearer(READ)

            assert_response 400
            assert_equal ["op=record kind=- outcome=invalid status=400"],
              lines.grep(/event=api_admin_open_library /).map { |line| line[/op=.*/] }
          end

          test "a work's editions are paged with the total and the work" do
            AdminLookup.any_instance.expects(:editions_page)
              .with("OL52267W", limit: 50, offset: 50, language: "eng", year: 1895)
              .returns(Listing.new(records: [listed_edition_value], total: 1146, source_version: VERSION))

            get "/api/v1/admin/open_library/editions",
              params: {work: "https://openlibrary.org/works/OL52267W/The_Time_Machine", language: "eng", year: 1895, page: 2},
              headers: bearer(READ)

            assert_api_response_conform(status: 200, api: :admin)
            assert_equal [2, 50, 1146, 23, "2026-11-30"], json[:meta].values_at(:page, :per_page, :total_count, :total_pages, :source_version)
            assert_equal({key: "OL52267W", url: "https://openlibrary.org/works/OL52267W"}, json[:meta][:work])
            assert_equal "https://openlibrary.org/books/OL7353617M", json[:data].first[:url]
            next_link = URI.parse(json[:links][:next])
            assert_equal "/api/v1/admin/open_library/editions", next_link.path
            assert_equal({"page" => "3", "per_page" => "50", "work" => "OL52267W", "language" => "eng", "year" => "1895"},
              Rack::Utils.parse_query(next_link.query))
          end

          test "filters are sent only when given" do
            AdminLookup.any_instance.expects(:editions_page).with("OL1W", limit: 50, offset: 0, language: nil, year: nil)
              .returns(Listing.new(records: [], total: 0, source_version: VERSION))

            get "/api/v1/admin/open_library/editions", params: {work: "OL1W"}, headers: bearer(READ)

            assert_api_response_conform(status: 200, api: :admin)
            assert_equal [], json[:data]
            assert_equal({"page" => "1", "per_page" => "50", "work" => "OL1W"},
              Rack::Utils.parse_query(URI.parse(json[:links][:self]).query))
          end

          test "work must be a work" do
            AdminLookup.expects(:new).never

            ["OL1M", "OL1A", "https://openlibrary.org/isbn/1", "War and Peace"].each do |ref|
              get "/api/v1/admin/open_library/editions", params: {work: ref}, headers: bearer(READ)

              assert_api_response_conform(status: 422, api: :admin)
            end
          end

          test "an unreadable work or author is told what that parameter takes" do
            AdminLookup.expects(:new).never

            [["editions", :work], ["author_works", :author]].each do |path, name|
              get "/api/v1/admin/open_library/#{path}", params: {name => "War and Peace"}, headers: bearer(READ)

              assert_api_response_conform(status: 422, api: :admin)
              assert_includes json[:detail], "#{name} must be"
              refute_includes json[:detail], "edition"
            end
          end

          test "a language code is sent lowercased, and meta and links carry it that way" do
            AdminLookup.any_instance.expects(:editions_page).with("OL1W", limit: 50, offset: 0, language: "eng", year: nil)
              .returns(Listing.new(records: [], total: 0, source_version: VERSION))

            get "/api/v1/admin/open_library/editions", params: {work: "OL1W", language: "ENG"}, headers: bearer(READ)

            assert_api_response_conform(status: 200, api: :admin)
            assert_equal "eng", Rack::Utils.parse_query(URI.parse(json[:links][:self]).query)["language"]
          end

          test "a language that is not a three-letter code is a 422 and never reaches the service" do
            AdminLookup.expects(:new).never

            ["en", "English", "e1g", "en\u212A"].each do |language|
              get "/api/v1/admin/open_library/editions", params: {work: "OL1W", language: language}, headers: bearer(READ)

              assert_api_response_conform(status: 422, api: :admin)
              assert_includes json[:detail], "three-letter"
            end
          end

          test "a missing work or author is a 400" do
            AdminLookup.expects(:new).never

            ["editions", "author_works"].each do |path|
              get "/api/v1/admin/open_library/#{path}", headers: bearer(READ)

              assert_api_response_conform(status: 400, api: :admin)
            end
          end

          test "bad paging and a bad filter are 400s that never reach the service" do
            AdminLookup.any_instance.expects(:editions_page).never

            [{per_page: 101}, {page: 0}, {year: "189x"}, {year: 10000}, {language: "x" * 17}, {language: ""}].each do |extra|
              get "/api/v1/admin/open_library/editions", params: {work: "OL1W"}.merge(extra), headers: bearer(READ)

              assert_api_response_conform(status: 400, api: :admin)
            end
          end

          test "a page past the end is a normal empty answer" do
            AdminLookup.any_instance.expects(:editions_page).with("OL1W", limit: 50, offset: 49900, language: nil, year: nil)
              .returns(Listing.new(records: [], total: 1146, source_version: VERSION))

            get "/api/v1/admin/open_library/editions", params: {work: "OL1W", page: 999}, headers: bearer(READ)

            assert_api_response_conform(status: 200, api: :admin)
            assert_equal [], json[:data]
            assert_equal 1146, json[:meta][:total_count]
            assert_nil json[:links][:next]
          end

          test "an unknown work is a 404 and an unreachable service a 503" do
            AdminLookup.any_instance.stubs(:editions_page).raises(Exceptions::NotFoundError.new("Not found", 404, '{"detail":"unknown work: OL1W"}'))
            get "/api/v1/admin/open_library/editions", params: {work: "OL1W"}, headers: bearer(READ)
            assert_api_response_conform(status: 404, api: :admin)

            AdminLookup.any_instance.stubs(:editions_page).raises(Exceptions::RouteMissingError.new("x", 404, nil))
            get "/api/v1/admin/open_library/editions", params: {work: "OL1W"}, headers: bearer(READ)
            assert_api_response_conform(status: 503, api: :admin)
          end

          test "an author's works are paged with the total and the author" do
            AdminLookup.any_instance.expects(:author_works_page).with("OL23919A", limit: 10, offset: 20)
              .returns(Listing.new(records: [shelf_value], total: 312, source_version: VERSION))

            get "/api/v1/admin/open_library/author_works", params: {author: "OL23919A", page: 3, per_page: 10}, headers: bearer(READ)

            assert_api_response_conform(status: 200, api: :admin)
            assert_equal [3, 312, 32, "2026-11-30"], json[:meta].values_at(:page, :total_count, :total_pages, :source_version)
            assert_equal "https://openlibrary.org/works/OL45804W", json[:data].first[:url]
            assert_equal({key: "OL23919A", url: "https://openlibrary.org/authors/OL23919A"}, json[:meta][:author])
            assert_equal({"page" => "4", "per_page" => "10", "author" => "OL23919A"},
              Rack::Utils.parse_query(URI.parse(json[:links][:next]).query))
          end

          test "author must be an author" do
            AdminLookup.expects(:new).never

            ["OL1W", "OL1M", "https://openlibrary.org/isbn/1"].each do |ref|
              get "/api/v1/admin/open_library/author_works", params: {author: ref}, headers: bearer(READ)

              assert_api_response_conform(status: 422, api: :admin)
            end
          end

          test "a list call writes its log line, a 400 included" do
            AdminLookup.any_instance.stubs(:author_works_page)
              .returns(Listing.new(records: [], total: 0, source_version: VERSION))
            lines = []
            Rails.logger.stubs(:info).with { |line| lines << line.to_s }

            get "/api/v1/admin/open_library/author_works", params: {author: "OL1A"}, headers: bearer(READ)
            get "/api/v1/admin/open_library/editions", params: {work: "OL1W", page: 0}, headers: bearer(READ)

            assert_equal ["op=author_works kind=author outcome=ok status=200",
              "op=editions kind=work outcome=invalid status=400"],
              lines.grep(/event=api_admin_open_library /).map { |line| line[/op=.*/] }
          end

          test "isbn picks isbn13 or isbn10 by the cleaned value's length" do
            {"978-0-14-032872-1" => ["isbn13", "9780140328721"], "0 14 032872 x" => ["isbn10", "014032872X"],
             "978–0–14–032872–1" => ["isbn13", "9780140328721"]}.each do |value, (type, clean)|
              AdminLookup.any_instance.expects(:identifier_hits).with(type, clean)
                .returns(Listing.new(records: [hit_value], total: 1, source_version: VERSION))

              find_identifier(type: "isbn", value: value)

              assert_api_response_conform(status: 200, api: :admin)
            end
          end

          test "an isbn that is neither 10 nor 13 characters is a 422 and never reaches the service" do
            AdminLookup.any_instance.expects(:identifier_hits).never

            ["123456789", "97801403287210", "x", "- -", "ISBN 9780140328721"].each do |value|
              find_identifier(type: "isbn", value: value)

              assert_api_response_conform(status: 422, api: :admin)
            end
          end

          test "a value with a slash or of dots only is a 422 and never reaches the service" do
            AdminLookup.expects(:new).never

            [["goodreads", "https://www.goodreads.com/book/show/4671"], ["lccn", "agr 62000298//r862"],
              ["oclc", "."], ["oclc", ".."]].each do |type, value|
              find_identifier(type: type, value: value)

              assert_api_response_conform(status: 422, api: :admin)
              assert_includes json[:detail], "slash"
            end
          end

          test "the six service types pass through with the value as sent" do
            %w[isbn13 isbn10 oclc lccn asin goodreads].each do |type|
              AdminLookup.any_instance.expects(:identifier_hits).with(type, "ab-12 345")
                .returns(Listing.new(records: [], total: 0, source_version: VERSION))

              find_identifier(type: type, value: " ab-12 345 ")

              assert_response 200
            end
          end

          test "a hit lists the work and the editions that carry the identifier, with urls" do
            AdminLookup.any_instance.stubs(:identifier_hits).returns(Listing.new(records: [hit_value], total: 1, source_version: VERSION))

            find_identifier(type: "isbn13", value: "9780140328721")

            assert_api_response_conform(status: 200, api: :admin)
            hit = json[:data].first
            assert_equal({key: "OL45804W", url: "https://openlibrary.org/works/OL45804W"}, hit[:work])
            assert_equal [{key: "OL7353617M", url: "https://openlibrary.org/books/OL7353617M"}], hit[:editions]
            assert_equal [["OL999W"], "isbn13", "9780140328721"], hit.values_at(:redirected_from, :id_type, :value)
            assert_equal "2026-11-30", json[:meta][:source_version]
          end

          test "an identifier on no work is a 200 with an empty list" do
            AdminLookup.any_instance.stubs(:identifier_hits).returns(Listing.new(records: [], total: 0, source_version: VERSION))

            find_identifier(type: "oclc", value: "1")

            assert_api_response_conform(status: 200, api: :admin)
            assert_equal [], json[:data]
          end

          test "a missing or unknown type and a missing value are 400s" do
            AdminLookup.expects(:new).never

            [{value: "1"}, {type: "ean", value: "1"}, {type: "oclc"}, {type: "oclc", value: "1" * 256}].each do |params|
              find_identifier(params)

              assert_api_response_conform(status: 400, api: :admin)
            end
          end

          test "a value the service rejects for its type is a 422 carrying the service's detail" do
            AdminLookup.any_instance.stubs(:identifier_hits)
              .raises(Exceptions::ClientError.new("Client error: 422", 422, %({"detail":"'abc' is not a valid isbn13 identifier"})))

            find_identifier(type: "isbn13", value: "abc")

            assert_api_response_conform(status: 422, api: :admin)
            assert_includes json[:detail], "not a valid isbn13"
          end

          test "an identifier lookup on an unreachable service is a 503" do
            AdminLookup.any_instance.stubs(:identifier_hits).raises(Exceptions::TimeoutError.new("t"))

            find_identifier(type: "oclc", value: "1")

            assert_api_response_conform(status: 503, api: :admin)
          end

          test "an identifier call writes its log line with the type, a 400 included" do
            AdminLookup.any_instance.stubs(:identifier_hits).returns(Listing.new(records: [], total: 0, source_version: VERSION))
            lines = []
            Rails.logger.stubs(:info).with { |line| lines << line.to_s }

            find_identifier(type: "isbn", value: "9780140328721")
            find_identifier(type: "oclc")
            find_identifier(value: "1")

            assert_equal ["op=identifier kind=isbn13 outcome=ok status=200",
              "op=identifier kind=oclc outcome=invalid status=400",
              "op=identifier kind=- outcome=invalid status=400"],
              lines.grep(/event=api_admin_open_library /).map { |line| line[/op=.*/] }
          end

          test "requires the admin read scope" do
            get "/api/v1/admin/open_library/record?ref=OL1W", headers: bearer(MEMBER)

            assert_response 403
          end
        end
      end
    end
  end
end
