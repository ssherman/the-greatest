# frozen_string_literal: true

require "test_helper"

module DataImporters
  module Books
    module Book
      module Providers
        class OpenLibraryTest < ActiveSupport::TestCase
          BASE_URL = "http://open-library.test:8080"

          def setup
            # Sidekiq runs inline in tests; a real author import would
            # enqueue the Wikidata step.
            ::Books::Authors::WikidataJob.stubs(:perform_async)
            @client = ::Books::OpenLibrary::Client.new(
              config: ::Books::OpenLibrary::Configuration.new(base_url: BASE_URL),
              breaker: ::Books::OpenLibrary::CircuitBreaker.new(
                key: "test:providers:open_library",
                failure_threshold: 5,
                cooldown: 60,
                redis: ::Books::OpenLibrary::FakeRedis.new
              )
            )
            @provider = Providers::OpenLibrary.new(client: @client)
          end

          # ----------------------------------------------------------- fixtures

          def source_version_hash
            {"source" => "openlibrary", "dump_date" => "2026-07-31", "normalizer_version" => 1,
             "pipeline_version" => 1, "matcher_version" => 2}
          end

          def diff_entry(field:, ours:, theirs:, kind:)
            {"field" => field.to_s, "ours" => ours, "theirs" => theirs, "kind" => kind}
          end

          def candidate_hash(key:, diff:, verdict: "accept", record: nil)
            {
              "key" => {"source" => "openlibrary", "key" => key},
              "score" => 0.9,
              "rules" => ["identifier"],
              "margin" => 0.4,
              "verdict" => verdict,
              "evidence" => {},
              "conflicts" => [],
              "diff" => diff,
              "record" => record
            }
          end

          def resolve_response(verdict:, key: "OL468431W", reason: "identifier match", diff: [], record: nil)
            {
              "source_version" => source_version_hash,
              "data" => {
                "decision" => {
                  "verdict" => verdict,
                  "key" => (verdict == "accept") ? {"source" => "openlibrary", "key" => key} : nil,
                  "score" => (verdict == "abstain") ? nil : 0.9,
                  "margin" => 0.4,
                  "reason" => reason
                },
                "guards_tripped" => [],
                "volume_guards_tripped" => [],
                "candidates" => (verdict == "accept") ? [candidate_hash(key: key, diff: diff, record: record)] : []
              }
            }
          end

          def stub_resolve(body)
            stub_request(:post, "#{BASE_URL}/resolve").to_return(status: 200, body: body.to_json)
          end

          # -------------------------------------------------------------- accept

          test "accept verdict fills empty fields and reports them in data_populated" do
            book = ::Books::Book.new(title: "The Great Gatsby")
            stub_resolve(resolve_response(verdict: "accept", key: "OL468431W", diff: [
              diff_entry(field: "first_published_year", ours: nil, theirs: 1925, kind: "fill"),
              diff_entry(field: "description", ours: nil, theirs: "A story of the Jazz Age", kind: "fill")
            ]))

            result = @provider.populate(book, query: nil)

            assert result.success?
            assert_equal 1925, book.first_published_year
            assert_equal "A story of the Jazz Age", book.primary_description.content
            assert_equal "openlibrary", book.primary_description.source
            assert_equal "https://openlibrary.org/works/OL468431W", book.primary_description.source_url
            assert_predicate book.primary_description, :license_cc0?
            assert_nil book.description
            assert_equal "The Great Gatsby", book.title
            assert_includes result.data_populated, "first_published_year"
            assert_includes result.data_populated, "description"
          end

          test "a subtitle fill the title already ends with is not written" do
            book = ::Books::Book.new(title: "Whatever It Takes: Harlem and America")
            stub_resolve(resolve_response(verdict: "accept", diff: [
              diff_entry(field: "subtitle", ours: nil, theirs: "Harlem and America", kind: "fill")
            ]))

            result = @provider.populate(book, query: nil)

            assert result.success?
            assert_nil book.subtitle
            refute_includes result.data_populated, "subtitle"
          end

          # ------------------------------------------------------- conflict/enrichment

          test "a conflict on a populated field is left alone and reported as skipped" do
            book = ::Books::Book.new(title: "War and Peace", first_published_year: 1926)
            stub_resolve(resolve_response(verdict: "accept", diff: [
              diff_entry(field: "first_published_year", ours: 1926, theirs: 1925, kind: "conflict")
            ]))

            result = @provider.populate(book, query: nil)

            assert result.success?
            assert_equal 1926, book.first_published_year
            assert_includes result.data_populated, "skipped:first_published_year"
          end

          test "an enrichment on a populated field is left alone and reported as skipped" do
            book = ::Books::Book.new(title: "War and Peace")
            book.assign_description(source: :manual, content: "Our own description")
            stub_resolve(resolve_response(verdict: "accept", diff: [
              diff_entry(field: "description", ours: "Our own description", theirs: "Their longer description", kind: "enrichment")
            ]))

            result = @provider.populate(book, query: nil)

            assert result.success?
            assert_equal "Our own description", book.primary_description.content
            assert_nil book.description
            assert_includes result.data_populated, "skipped:description"
          end

          # ---------------------------------------------------------- abstain/reject

          test "abstain verdict populates nothing and returns a failure naming the reason" do
            book = ::Books::Book.new(title: "The Great Gatsby")
            stub_resolve(resolve_response(verdict: "abstain", reason: "margin too small"))

            result = @provider.populate(book, query: nil)

            refute result.success?
            assert_nil book.first_published_year
            assert_nil book.description
            assert_nil book.primary_description
            assert_includes result.errors.join, "margin too small"
          end

          test "reject verdict populates nothing and returns a failure" do
            book = ::Books::Book.new(title: "The Great Gatsby")
            stub_resolve(resolve_response(verdict: "reject", reason: "no plausible candidate"))

            result = @provider.populate(book, query: nil)

            refute result.success?
            assert_nil book.first_published_year
            assert_nil book.description
            assert_nil book.primary_description
            assert_includes result.errors.join, "no plausible candidate"
          end

          # -------------------------------------------------------------- identifier

          test "the accepted work key is written via find_or_initialize_by, never build" do
            book = books_books(:war_and_peace)
            stub_resolve(resolve_response(verdict: "accept", key: "OL262758W", diff: []))

            2.times do
              result = @provider.populate(book, query: nil)
              assert result.success?
              book.save!
            end

            identifiers = book.identifiers.where(identifier_type: :books_work_openlibrary_id)
            assert_equal 1, identifiers.count
            assert_equal "OL262758W", identifiers.first.value
          end

          test "an accepted work key is written as open_library and query identifiers as goodreads_import" do
            stub_resolve(resolve_response(verdict: "accept", key: "OL262758W"))
            book = ::Books::Book.new(title: "War and Peace")
            query = DataImporters::Books::Book::ImportQuery.new(title: "War and Peace", isbn13: ["9780140449136"], goodreads_id: ["656"])

            assert @provider.populate(book, query: query).success?

            assert book.identifiers.find { |i| i.identifier_type == "books_work_openlibrary_id" }.source_open_library?
            assert book.identifiers.find { |i| i.identifier_type == "books_work_isbn13" }.source_goodreads_import?
            assert book.identifiers.find { |i| i.identifier_type == "books_work_goodreads_id" }.source_goodreads_import?
          end

          test "a provider built with another query_identifier_source gives it to the query identifiers" do
            stub_resolve(resolve_response(verdict: "accept", key: "OL262758W"))
            provider = Providers::OpenLibrary.new(client: @client, query_identifier_source: :amazon)
            book = ::Books::Book.new(title: "War and Peace")
            query = DataImporters::Books::Book::ImportQuery.new(title: "War and Peace", isbn13: ["9780140449136"])

            assert provider.populate(book, query: query).success?

            assert book.identifiers.find { |i| i.identifier_type == "books_work_isbn13" }.source_amazon?
          end

          test "an accepted work key the book already holds keeps its source" do
            book = books_books(:war_and_peace)
            Identifier.create!(identifiable: book, identifier_type: :books_work_openlibrary_id, value: "OL262758W", source: :legacy)
            stub_resolve(resolve_response(verdict: "accept", key: "OL262758W"))

            assert @provider.populate(book, query: nil).success?
            book.save!

            assert Identifier.find_by!(identifiable: book, identifier_type: :books_work_openlibrary_id, value: "OL262758W").source_legacy?
          end

          test "a trusted work key is written as open_library" do
            provider = Providers::OpenLibrary.new(client: @client, trust_work_key: true)
            stub_resolve(resolve_response(verdict: "abstain"))
            book = ::Books::Book.new(title: "The Chosen")

            provider.populate(book, query: DataImporters::Books::Book::ImportQuery.new(title: "The Chosen", open_library_work_key: "OL7W"))

            assert book.identifiers.find { |i| i.identifier_type == "books_work_openlibrary_id" }.source_open_library?
          end

          # ------------------------------------------------------------ description

          test "a description fill is written via assign_description, never a second row on a re-run" do
            book = ::Books::Book.new(title: "The Great Gatsby")
            stub_resolve(resolve_response(verdict: "accept", key: "OL468431W", diff: [
              diff_entry(field: "description", ours: nil, theirs: "A story of the Jazz Age", kind: "fill")
            ]))

            2.times do
              result = @provider.populate(book, query: nil)
              assert result.success?
              book.save!
            end

            descriptions = book.descriptions.where(source: :openlibrary)
            assert_equal 1, descriptions.count
            assert_equal "A story of the Jazz Age", descriptions.first.content
            assert_nil book.description
          end

          # -------------------------------------------------------- error handling

          test "a CircuitOpenError is caught and converted to a failure result" do
            fake_redis = ::Books::OpenLibrary::FakeRedis.new
            breaker = ::Books::OpenLibrary::CircuitBreaker.new(
              key: "test:providers:open_library:open",
              failure_threshold: 5,
              cooldown: 60,
              redis: fake_redis
            )
            # Pre-open the breaker directly rather than burning five failing
            # requests -- exercises the same open? branch with less setup.
            fake_redis.hset("circuit:test:providers:open_library:open", "opened_at", Time.current.to_f.to_s)
            client = ::Books::OpenLibrary::Client.new(
              config: ::Books::OpenLibrary::Configuration.new(base_url: BASE_URL),
              breaker: breaker
            )
            provider = Providers::OpenLibrary.new(client: client)
            book = ::Books::Book.new(title: "The Great Gatsby")

            result = provider.populate(book, query: nil)

            refute result.success?
            assert_includes result.errors.join, "CircuitOpenError"
            assert_not_requested :post, "#{BASE_URL}/resolve"
          end

          test "a TimeoutError is caught and converted to a failure result" do
            # WebMock's own .to_timeout maps to Faraday::ConnectionFailed on
            # this adapter (see base_client_test.rb) -- raise
            # Faraday::TimeoutError directly to exercise this mapping.
            stub_request(:post, "#{BASE_URL}/resolve").to_raise(Faraday::TimeoutError)
            book = ::Books::Book.new(title: "The Great Gatsby")

            result = @provider.populate(book, query: nil)

            refute result.success?
            assert_includes result.errors.join, "TimeoutError"
          end

          # ------------------------------------------------------------- one call

          test "makes exactly one HTTP request per populate, and never a follow-up GET" do
            book = ::Books::Book.new(title: "The Great Gatsby")
            stub_resolve(resolve_response(verdict: "accept", diff: []))

            @provider.populate(book, query: nil)

            assert_requested :post, "#{BASE_URL}/resolve", times: 1
            assert_not_requested :get, /works\//
          end

          # --------------------------------------------------- request built from book

          test "builds the resolve request from the book's own state, not the query" do
            book = books_books(:war_and_peace)
            stub_resolve(resolve_response(verdict: "accept", diff: []))

            @provider.populate(book, query: nil)

            assert_requested(:post, "#{BASE_URL}/resolve") do |req|
              body = JSON.parse(req.body)
              body["title"] == "War and Peace" &&
                body["author_names"] == ["Leo Tolstoy"] &&
                body["isbn13"] == ["9780140447934"]
            end
          end

          test "R117: the request's description is the book's PRIMARY description content, never the legacy column" do
            book = ::Books::Book.new(title: "War and Peace")
            book.assign_description(source: :manual, content: "Our own description")
            book.save!
            stub_resolve(resolve_response(verdict: "accept", diff: []))

            @provider.populate(book, query: nil)

            assert_requested(:post, "#{BASE_URL}/resolve") do |req|
              JSON.parse(req.body)["description"] == "Our own description"
            end
          end

          test "R117: description is omitted from the request when the book has no primary description" do
            book = ::Books::Book.new(title: "The Great Gatsby")
            stub_resolve(resolve_response(verdict: "accept", diff: []))

            @provider.populate(book, query: nil)

            assert_requested(:post, "#{BASE_URL}/resolve") do |req|
              !JSON.parse(req.body).key?("description")
            end
          end

          # ---------------------------------------------------- R106: query never wins

          test "R106: a persisted book's own title, year, authors and identifiers win over a conflicting query" do
            book = books_books(:war_and_peace)
            query = ImportQuery.new(
              title: "War and Peace (a different edition title)",
              year: 1999,
              isbn13: ["9781234567897"]
            )
            stub_resolve(resolve_response(verdict: "accept", diff: []))

            @provider.populate(book, query: query)

            assert_requested(:post, "#{BASE_URL}/resolve") do |req|
              body = JSON.parse(req.body)
              body["title"] == "War and Peace" &&
                body["year"] == 1869 &&
                body["author_names"] == ["Leo Tolstoy"] &&
                body["isbn13"].sort == %w[9780140447934 9781234567897].sort &&
                body["isbn13"].uniq == body["isbn13"] &&
                body["asin"] == ["B00JXPRBOU"] &&
                !body.key?("existing_ol_key")
            end
          end

          test "R106: existing_ol_key is sent when the query supplies an open_library_work_key" do
            book = books_books(:war_and_peace)
            query = ImportQuery.new(title: nil, open_library_work_key: "OL999W")
            stub_resolve(resolve_response(verdict: "accept", diff: []))

            @provider.populate(book, query: query)

            assert_requested(:post, "#{BASE_URL}/resolve") do |req|
              JSON.parse(req.body)["existing_ol_key"] == "OL999W"
            end
          end

          # ------------------------------------------------------ authors/subjects

          test "authors and subjects diff entries are never applied or reported" do
            book = ::Books::Book.new(title: "The Great Gatsby")
            stub_resolve(resolve_response(verdict: "accept", diff: [
              diff_entry(field: "authors", ours: [], theirs: ["F. Scott Fitzgerald"], kind: "fill"),
              diff_entry(field: "subjects", ours: [], theirs: ["Fiction"], kind: "fill")
            ]))

            result = @provider.populate(book, query: nil)

            assert result.success?
            assert_empty result.data_populated
            assert_empty book.authors
          end

          # ---------------------------------------------------- authors: accept path

          def work_with_authors(authors)
            {
              "key" => {"source" => "openlibrary", "key" => "OL468431W"}, "redirected_from" => [], "title" => "Hadji Murat",
              "subtitle" => nil, "description" => nil, "subjects" => [], "year_evidence" => nil, "popularity" => nil,
              "authors" => authors.map { |key, name| {"key" => {"source" => "openlibrary", "key" => key}, "name" => name} }
            }
          end

          def author_result(author, created: false)
            DataImporters::ImportResult.new(item: author, provider_results: [], success: true, created: created)
          end

          test "an accept links the work's authors through the author importer, by key and name, in Open Library's order" do
            book = ::Books::Book.new(title: "Hadji Murat")
            stub_resolve(resolve_response(verdict: "accept", record: work_with_authors([["OL2A", "Stephen King"], ["OL1A", "Leo Tolstoy"]])))
            ::DataImporters::Books::Author::Importer.expects(:call)
              .with(name: "Stephen King", open_library_author_key: "OL2A", work_titles: ["Hadji Murat"], providers: [:open_library], provisional: false).returns(author_result(books_authors(:king)))
            ::DataImporters::Books::Author::Importer.expects(:call)
              .with(name: "Leo Tolstoy", open_library_author_key: "OL1A", work_titles: ["Hadji Murat"], providers: [:open_library], provisional: false).returns(author_result(books_authors(:tolstoy)))

            result = @provider.populate(book, query: nil)

            assert_includes result.data_populated, "authors"
            assert_equal [[books_authors(:king), 1], [books_authors(:tolstoy), 2]], book.book_authors.map { |l| [l.author, l.position] }
          end

          test "a work author with a key but no name is imported by key" do
            book = ::Books::Book.new(title: "Hadji Murat")
            stub_resolve(resolve_response(verdict: "accept", record: work_with_authors([["OL1A", nil]])))
            ::DataImporters::Books::Author::Importer.expects(:call)
              .with(name: nil, open_library_author_key: "OL1A", work_titles: ["Hadji Murat"], providers: [:open_library], provisional: false).returns(author_result(books_authors(:tolstoy)))

            @provider.populate(book, query: nil)

            assert_equal [books_authors(:tolstoy)], book.book_authors.map(&:author)
          end

          test "an accept for a book that already has authors leaves them alone" do
            book = books_books(:war_and_peace)
            stub_resolve(resolve_response(verdict: "accept", record: work_with_authors([["OL2A", "Stephen King"]])))
            ::DataImporters::Books::Author::Importer.expects(:call).never

            result = @provider.populate(book, query: nil)

            assert_not_includes result.data_populated, "authors"
          end

          test "an accept remembers the work authors this import created" do
            ids = []
            provider = Providers::OpenLibrary.new(client: @client, new_author_ids: ids)
            created = ::Books::Author.create!(name: "Anna Brenner")
            stub_resolve(resolve_response(verdict: "accept", record: work_with_authors([["OL77A", "Anna Brenner"], ["OL1A", "Leo Tolstoy"]])))
            ::DataImporters::Books::Author::Importer.expects(:call)
              .with(name: "Anna Brenner", open_library_author_key: "OL77A", work_titles: ["Hadji Murat"], providers: [:open_library], provisional: false)
              .returns(author_result(created, created: true))
            ::DataImporters::Books::Author::Importer.expects(:call)
              .with(name: "Leo Tolstoy", open_library_author_key: "OL1A", work_titles: ["Hadji Murat"], providers: [:open_library], provisional: false)
              .returns(author_result(books_authors(:tolstoy)))

            provider.populate(::Books::Book.new(title: "Hadji Murat"), query: nil)

            assert_equal [created.id], ids
          end

          test "an accept whose candidate carries no work record links nothing and still succeeds" do
            ::DataImporters::Books::Author::Importer.expects(:call).never
            stub_resolve(resolve_response(verdict: "accept"))

            assert @provider.populate(::Books::Book.new(title: "Hadji Murat"), query: nil).success?
          end

          # ------------------------------------------------------- match reuse

          test "a new book reuses the match's resolution and makes no request" do
            book = ::Books::Book.new(title: "The Great Gatsby")
            resolution = ::Books::OpenLibrary::Resolution.from_response(resolve_response(verdict: "accept", key: "OL468431W", diff: [
              diff_entry(field: "first_published_year", ours: nil, theirs: 1925, kind: "fill")
            ]))
            match = DataImporters::Match.new(outcome: :unmatched, external_resolution: resolution)

            result = @provider.populate(book, query: nil, match: match)

            assert result.success?
            assert_equal 1925, book.first_published_year
            assert_equal "OL468431W", book.identifiers.find { |i| i.identifier_type == "books_work_openlibrary_id" }&.value
            assert_not_requested(:post, "#{BASE_URL}/resolve")
          end

          test "a persisted book resolves from its own state even when the match carries a resolution" do
            book = books_books(:war_and_peace)
            stub_resolve(resolve_response(verdict: "abstain", reason: "own state"))
            match = DataImporters::Match.new(outcome: :matched, record: book,
              external_resolution: ::Books::OpenLibrary::Resolution.from_response(resolve_response(verdict: "accept")))

            result = @provider.populate(book, query: nil, match: match)

            refute result.success?
            assert_includes result.errors.join, "own state"
            assert_requested(:post, "#{BASE_URL}/resolve", body: hash_including("title" => book.title))
          end

          test "a new book whose match carries no resolution calls the service" do
            book = ::Books::Book.new(title: "The Great Gatsby")
            stub_resolve(resolve_response(verdict: "abstain", reason: "no resolution on the match"))

            result = @provider.populate(book, query: nil, match: DataImporters::Match.new(outcome: :unmatched))

            refute result.success?
            assert_requested(:post, "#{BASE_URL}/resolve")
          end

          test "a trusted work key wins over the service's accept: that candidate's facts and key are applied" do
            provider = Providers::OpenLibrary.new(client: @client, trust_work_key: true)
            body = resolve_response(verdict: "accept", key: "OL1W")
            body["data"]["candidates"] << candidate_hash(key: "OL2W", verdict: "reject",
              diff: [diff_entry(field: "first_published_year", ours: nil, theirs: 1951, kind: "fill")])
            stub_resolve(body)
            book = ::Books::Book.new(title: "The Chosen")
            query = DataImporters::Books::Book::ImportQuery.new(title: "The Chosen", open_library_work_key: "OL2W")

            result = provider.populate(book, query: query)

            assert result.success?
            assert_equal ["OL2W"], book.identifiers.select { |i| i.identifier_type == "books_work_openlibrary_id" }.map(&:value)
            assert_equal 1951, book.first_published_year
          end

          test "a trusted work key the service did not return is still stamped" do
            provider = Providers::OpenLibrary.new(client: @client, trust_work_key: true)
            stub_resolve(resolve_response(verdict: "abstain"))
            book = ::Books::Book.new(title: "The Chosen")

            result = provider.populate(book, query: DataImporters::Books::Book::ImportQuery.new(title: "The Chosen", open_library_work_key: "OL7W"))

            assert result.success?
            assert_equal ["OL7W"], book.identifiers.select { |i| i.identifier_type == "books_work_openlibrary_id" }.map(&:value)
          end

          test "an accepted work the book rejected fills nothing and fails" do
            book = books_books(:war_and_peace)
            book.update_columns(first_published_year: nil)
            ::Books::IdentifierRejection.create!(book: book, family: :openlibrary_work, value: "OL468431W", note: "wrong", rejected_by: users(:admin_user), removed_rows: [])
            stub_resolve(resolve_response(verdict: "accept", key: "OL468431W", diff: [
              diff_entry(field: "first_published_year", ours: nil, theirs: 1869, kind: "fill")
            ]))

            result = @provider.populate(book, query: nil)

            refute result.success?
            assert_nil book.first_published_year
            refute book.identifiers.exists?(value: "OL468431W")
          end

          test "a trusted work key the book rejected fails without stamping" do
            provider = Providers::OpenLibrary.new(client: @client, trust_work_key: true)
            stub_resolve(resolve_response(verdict: "abstain"))
            book = books_books(:war_and_peace)
            ::Books::IdentifierRejection.create!(book: book, family: :openlibrary_work, value: "OL7W", note: "wrong", rejected_by: users(:admin_user), removed_rows: [])

            result = provider.populate(book, query: DataImporters::Books::Book::ImportQuery.new(title: book.title, open_library_work_key: "OL7W"))

            refute result.success?
            refute book.identifiers.exists?(value: "OL7W")
          end

          test "a trusted work key is stamped even when /resolve fails" do
            provider = Providers::OpenLibrary.new(client: @client, trust_work_key: true)
            stub_request(:post, "#{BASE_URL}/resolve").to_return(status: 500, body: "{}")
            book = ::Books::Book.new(title: "The Chosen")

            result = provider.populate(book, query: DataImporters::Books::Book::ImportQuery.new(title: "The Chosen", open_library_work_key: "OL7W"))

            assert result.success?
            assert_equal ["OL7W"], book.identifiers.select { |i| i.identifier_type == "books_work_openlibrary_id" }.map(&:value)
          end

          test "without trust, a /resolve failure is still a failure" do
            stub_request(:post, "#{BASE_URL}/resolve").to_return(status: 500, body: "{}")
            book = ::Books::Book.new(title: "The Chosen")

            result = @provider.populate(book, query: DataImporters::Books::Book::ImportQuery.new(title: "The Chosen", open_library_work_key: "OL7W"))

            assert_not result.success?
            assert_empty book.identifiers.select { |i| i.identifier_type == "books_work_openlibrary_id" }
          end

          test "without trust, the query's work key does not override the service's accept" do
            body = resolve_response(verdict: "accept", key: "OL1W")
            body["data"]["candidates"] << candidate_hash(key: "OL2W", verdict: "reject", diff: [])
            stub_resolve(body)
            book = ::Books::Book.new(title: "The Chosen")

            @provider.populate(book, query: DataImporters::Books::Book::ImportQuery.new(title: "The Chosen", open_library_work_key: "OL2W"))

            assert_equal ["OL1W"], book.identifiers.select { |i| i.identifier_type == "books_work_openlibrary_id" }.map(&:value)
          end
        end
      end
    end
  end
end
