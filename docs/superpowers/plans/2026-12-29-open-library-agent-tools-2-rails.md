# Open Library Agent Tools, Part 2: Rails Tools — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give admin agents four MCP tools that read Open Library records from our own data service, and make `fetch_page` refuse `openlibrary.org`.

**Architecture:** Four `GET` operations in the admin OpenAPI document become four tools through the existing `x-mcp` generation. One controller serves them through `Books::OpenLibrary::AdminLookup`, a thin facade over the existing typed client that owns three things the import jobs must not inherit: a separate circuit breaker, the rule that tells "no such record" from "no such route", and envelope-carrying results. `Books::OpenLibrary::Ref` parses keys and `openlibrary.org` URLs once, for the tools and for the `fetch_page` refusal.

**Tech Stack:** Rails 8, Minitest + Mocha + fixtures, the `mcp` gem via `Mcp::Catalog`, Faraday client, standardrb.

**Spec:** `docs/superpowers/specs/2026-12-29-open-library-agent-tools-design.md` (sections 2 to 7).

**Depends on:** Part 1, merged as PR #683 and live on the `ol` VM since 2026-12-30. Its timing check passed. Measured there while a Goodreads import was running searches (14 `/resolve` calls completed in the three-minute window, the API at up to 757% CPU), four runs each: `GET /editions/OL3955085M` 0.4 to 1.4 s; `GET /works/OL52267W/editions/page` (1,146 editions) 2.4 to 4.4 s; `GET /authors/OL13066A/works/page` (10,259 works) 3.5 to 4.0 s. The Rails retrieval timeout is 10 s.

## Global Constraints

- Run every Rails command from `web-app/`. Before claiming done: `bin/rails test` and `bundle exec standardrb`. No brakeman. No system or E2E test is needed (no user-facing page).
- Create the controller with the Rails generator, never by hand. Do not create a module or namespace named `OpenLibrary` under `Api::V1::Admin::Books`; write `::Books::OpenLibrary::…` in full inside that namespace.
- `Books::OpenLibrary::Client#editions`, `#author_works`, `#identifier`, `#work`, `#author`, `Edition.from_record`, and `BaseClient`'s handling of 404 keep their behaviour and return types. The import and verification jobs call them.
- **Admin only** (Shane, 2026-12-29). All four operations go in `admin_openapi.yaml` alone, scope `books:admin:read`, `x-domain: books`. Nothing is added to the public `openapi.yaml`, so the public and member MCP endpoints and the `/developers` tool list never show them. Task 5 pins this with a test.
- Every answer carries `meta.source_version`: the dump date string (`"2026-11-30"`), from the service envelope's `source_version.dump_date`.
- Every record carries `url`: `https://openlibrary.org/works/<key>`, `/books/<key>` or `/authors/<key>`.
- Status split: 400 for a missing parameter, a bad paging value or an unknown `type` (`Api::Page::InvalidParameter`, as `find_by_identifier` does); 422 for a `ref`, `work` or `author` that cannot be read, and for the service's own 422 on an identifier value; 404 for a record the service lacks; 503 `service_unavailable` with detail "The Open Library data service is unavailable. Retry shortly." for everything else that goes wrong reaching it.
- The service is always stubbed in tests (Mocha). Controller tests assert behaviour (status, shape, what was asked of the service), never copy.
- `fetch_page` refuses exactly the hosts `openlibrary.org` and `www.openlibrary.org`, case-insensitive. Every other host, including `covers.openlibrary.org`, is fetched as before.
- Tool names are fixed: `get_open_library_record`, `list_open_library_editions`, `list_open_library_author_works`, `find_open_library_by_identifier`.
- The repository is public: no wording about another site's terms or blocking in code, comments, prompts or docs.
- Inside `module Api::V1::Admin` (controllers, the resource, and their tests) a bare `Books::` resolves to `Api::V1::Admin::Books` and raises `NameError`. Write `::Books::OpenLibrary::AdminLookup`, `::Books::OpenLibrary::Exceptions`, `::Books::OpenLibrary::Listing`, `::Books::OpenLibrary::Ref` in full. The test snippets in this plan use the short names for readability; in a test file, alias them once at the top of the class (`AdminLookup = ::Books::OpenLibrary::AdminLookup`, and so on).
- Never commit to `main`. Do not push or open a PR without asking Shane. Commit messages end with `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.

## Review Focus

1. **A look-alike host** (`openlibrary.org.example.com`, `notopenlibrary.org`) must not be read as an Open Library URL by `Ref`, and must not be refused by `fetch_page`. (Tasks 1, 6)
2. **A URL whose query string or slug holds another key** (`https://openlibrary.org/works/OL45804W/Fantastic_Mr_Fox?edition=key%3A/books/OL7353617M`) must resolve to the key in the path, `OL45804W`. (Task 1)
3. **A lowercase or padded key** (`" ol45804w "`) is what an agent pastes; it must resolve to `OL45804W`. (Task 1)
4. **An ISBN with hyphens, spaces or a lowercase `x`** under type `isbn`, and one that is neither 10 nor 13 characters once cleaned, which must be a 422 that never reaches the service. (Task 5)
5. **A 200 from the service that is not our JSON** (a proxy's HTML page) must be a 503, not a 500 and not an empty record. (Task 2)

## File Structure

| File | Responsibility |
|---|---|
| `app/lib/books/open_library/ref.rb` (new) | Parse a key, path or `openlibrary.org` URL into kind and key; build canonical URLs; say whether a host is Open Library's |
| `app/lib/books/open_library/edition_detail.rb`, `listing.rb` (new) | Values for one edition with its work, and for a list with its total and dump date |
| `app/lib/books/open_library/client.rb` | Four new methods that keep the envelope's version |
| `app/lib/books/open_library/admin_lookup.rb` (new) | Facade for the admin tools: own breaker, record-or-route 404 rule |
| `app/lib/books/open_library/exceptions.rb` | `RouteMissingError` |
| `app/lib/api/v1/admin/open_library_resource.rb` (new) | Record values to response hashes (beside the other admin resources) |
| `app/controllers/api/v1/admin/books/open_library_lookups_controller.rb` (new, generated) | The four actions, error mapping, one log line |
| `app/controllers/api/v1/admin/books/fetch_pages_controller.rb` | The host refusal |
| `config/routes.rb`, `config/api/v1/admin_openapi.yaml` | Routes and the four operations with `x-mcp` |
| `config/mcp/books/prompts/*.erb`, `config/mcp/books/admin_instructions.md` | The rule for agents |

---

### Task 1: `Books::OpenLibrary::Ref`

**Files:**
- Create: `web-app/app/lib/books/open_library/ref.rb`
- Test: `web-app/test/lib/books/open_library/ref_test.rb`

**Interfaces:**
- Produces:
  ```ruby
  module Books::OpenLibrary
    Ref = Data.define(:kind, :key)   # kind: :work | :edition | :author | :isbn; key: "OL45804W", or the ISBN text for :isbn
    class Ref
      class Invalid < StandardError; end
      HOSTS = %w[openlibrary.org www.openlibrary.org].freeze

      def self.parse(text) -> Ref            # raises Invalid
      def self.host?(host) -> true | false   # case-insensitive membership in HOSTS
      def self.url(kind, key) -> String      # "https://openlibrary.org/works/OL45804W"; :edition uses /books/
      def url -> String | nil                # nil for :isbn
    end
  end
  ```
  (Define `Invalid`, `HOSTS` and the class methods in the `Data.define` block; the shape above is the contract, not the syntax.)

- [ ] **Step 1: Write the failing tests**

```ruby
PARSES = {
  "OL45804W" => [:work, "OL45804W"],
  "OL7353617M" => [:edition, "OL7353617M"],
  "OL23919A" => [:author, "OL23919A"],
  " ol45804w " => [:work, "OL45804W"],
  "/works/OL45804W" => [:work, "OL45804W"],
  "/books/OL7353617M/Fantastic_Mr._Fox" => [:edition, "OL7353617M"],
  "https://openlibrary.org/works/OL45804W" => [:work, "OL45804W"],
  "http://www.OpenLibrary.org/authors/OL23919A/Roald_Dahl" => [:author, "OL23919A"],
  "https://openlibrary.org/works/OL45804W.json" => [:work, "OL45804W"],
  "https://openlibrary.org/works/OL45804W/editions.json" => [:work, "OL45804W"],
  "https://openlibrary.org/works/OL45804W/Fantastic_Mr_Fox?edition=key%3A/books/OL7353617M#x" => [:work, "OL45804W"],
  "https://openlibrary.org/isbn/9780140328721" => [:isbn, "9780140328721"],
  "https://openlibrary.org/isbn/0-14-032872-X.json" => [:isbn, "0-14-032872-X"]
}.freeze

INVALID = [
  nil, "", "   ", "OL45804", "OL45804X", "45804W", "War and Peace",
  "/works/OL7353617M",                                   # kind and key disagree
  "https://openlibrary.org/search?q=dahl", "https://openlibrary.org/",
  "https://openlibrary.org.example.com/works/OL45804W",  # look-alike host
  "https://notopenlibrary.org/works/OL45804W",
  "https://covers.openlibrary.org/b/id/1-S.jpg",
  "https://www.goodreads.com/book/show/OL45804W",
  "ftp://openlibrary.org/works/OL45804W"
].freeze

test "parses keys, paths and openlibrary.org URLs" do
  PARSES.each { |text, (kind, key)| assert_equal [kind, key], Ref.parse(text).deconstruct, text }
end

test "refuses what is not an Open Library work, edition, author or isbn reference" do
  INVALID.each { |text| assert_raises(Ref::Invalid, text.inspect) { Ref.parse(text) } }
end

test "host? is true only for openlibrary.org and www, in any case" do
  assert Ref.host?("openlibrary.org")
  assert Ref.host?("WWW.OpenLibrary.ORG")
  %w[covers.openlibrary.org blog.openlibrary.org openlibrary.org.example.com notopenlibrary.org].each { |h| refute Ref.host?(h), h }
  refute Ref.host?(nil)
end

test "builds the canonical page URL" do
  assert_equal "https://openlibrary.org/works/OL45804W", Ref.url(:work, "OL45804W")
  assert_equal "https://openlibrary.org/books/OL7353617M", Ref.parse("OL7353617M").url
  assert_equal "https://openlibrary.org/authors/OL23919A", Ref.url(:author, "OL23919A")
  assert_nil Ref.parse("https://openlibrary.org/isbn/9780140328721").url
end
```

- [ ] **Step 2: Run and see it fail**

Run: `bin/rails test test/lib/books/open_library/ref_test.rb`
Expected: `NameError: uninitialized constant Books::OpenLibrary::Ref`.

- [ ] **Step 3: Implement `Ref`**

Parse with `Addressable::URI` (already used by `FetchPagesController`). A bare key is matched first; otherwise take the path of an absolute http(s) URL whose host passes `host?`, or the text itself when it starts with `/`. Only the first two path segments matter: `works|books|authors` plus a key whose suffix letter agrees, or `isbn` plus a value; a trailing `.json` (or any `.ext`) on the second segment is dropped. Anything else raises `Invalid` with a message saying what is accepted.

- [ ] **Step 4: Run and see it pass**, then `bundle exec standardrb app/lib/books/open_library/ref.rb test/lib/books/open_library/ref_test.rb`.

- [ ] **Step 5: Commit** — `git commit -m "Open Library: parse a key or page URL into a reference"`

---

### Task 2: Client methods and `AdminLookup`

**Files:**
- Create: `web-app/app/lib/books/open_library/edition_detail.rb`, `listing.rb`, `admin_lookup.rb`
- Modify: `web-app/app/lib/books/open_library/client.rb`, `exceptions.rb`
- Test: `web-app/test/lib/books/open_library/client_test.rb` (extend), `admin_lookup_test.rb` (new)

**Interfaces:**
- Consumes: the part 1 routes: `GET /editions/{key}` → `{source_version, data: EditionRecord + work + redirected_from}`; `GET /works/{key}/editions/page?limit&offset&language&year` → `{source_version, data: {total, editions}}`; `GET /authors/{key}/works/page?limit&offset` → `{source_version, data: {total, works}}`. A missing record is a 404 whose JSON `detail` starts `unknown `.
- Produces:
  ```ruby
  # edition_detail.rb -- every Edition member, plus:
  EditionDetail = Data.define(*Edition.members, :work_key, :redirected_from, :source_version)
  EditionDetail.from_response(envelope) -> EditionDetail     # work_key nil when data["work"] is null

  # listing.rb
  Listing = Data.define(:records, :total, :source_version)    # source_version: symbol-keyed Hash, as Work#source_version

  # client.rb (new public methods; nothing existing changes)
  def edition(key) -> EditionDetail
  def editions_page(key, limit:, offset:, language: nil, year: nil) -> Listing   # records: [Edition]
  def author_works_page(key, limit:, offset:) -> Listing                         # records: [ShelfEntry]
  def identifier_hits(type, value) -> Listing                                    # records: [IdentifierHit], total = records.size

  # exceptions.rb
  class RouteMissingError < HttpError; end   # a 404 that is not the service saying "unknown <thing>"

  # admin_lookup.rb
  class AdminLookup
    BREAKER_KEY = "books:open_library:admin"
    def initialize(client: nil)              # default: Client.new(breaker: CircuitBreaker.new(key: BREAKER_KEY, failure_threshold: 5, cooldown: 60))
    def work(key) -> Work
    def author(key) -> Author
    def edition(key) -> EditionDetail
    def editions_page(key, limit:, offset:, language: nil, year: nil) -> Listing
    def author_works_page(key, limit:, offset:) -> Listing
    def identifier_hits(type, value) -> Listing
  end
  ```
  Every `AdminLookup` method raises `Exceptions::NotFoundError` only when the service's 404 body is JSON with a `detail` starting `unknown `; any other `NotFoundError` from the client is re-raised as `RouteMissingError` (same status code and body).

- [ ] **Step 1: Write the failing client tests** (follow `client_test.rb`'s existing `envelope` helper and request stubbing)

```ruby
test "edition returns the record with its work, redirects and source version" do
  stub_get("/editions/OL9M", envelope(edition_record("OL1M").merge(
    "work" => {"source" => "openlibrary", "key" => "OL10W"},
    "redirected_from" => [{"source" => "openlibrary", "key" => "OL9M"}]
  )))
  edition = @client.edition("OL9M")
  assert_equal ["OL1M", "OL10W", ["OL9M"], "2026-07-31"],
    [edition.key, edition.work_key, edition.redirected_from, edition.source_version[:dump_date]]
end

test "edition has a nil work_key when the service says the work is null" do
  stub_get("/editions/OL3M", envelope(edition_record("OL3M").merge("work" => nil, "redirected_from" => [])))
  assert_nil @client.edition("OL3M").work_key
end

test "editions_page sends limit, offset and only the filters given" do
  stub_get("/works/OL10W/editions/page", envelope("total" => 41, "editions" => [edition_record("OL1M")]),
    query: {"limit" => "25", "offset" => "50", "language" => "eng"})
  page = @client.editions_page("OL10W", limit: 25, offset: 50, language: "eng")
  assert_equal [41, ["OL1M"], "2026-07-31"], [page.total, page.records.map(&:key), page.source_version[:dump_date]]
end

test "author_works_page returns shelf entries with the total" do
  stub_get("/authors/OL1A/works/page", envelope("total" => 3, "works" => [shelf_record("OL10W")]),
    query: {"limit" => "25", "offset" => "0"})
  page = @client.author_works_page("OL1A", limit: 25, offset: 0)
  assert_equal [3, ["OL10W"]], [page.total, page.records.map(&:key)]
end

test "identifier_hits keeps the source version that identifier drops" do
  stub_get("/identifiers/isbn13/9780140328721", envelope([hit_record("OL45804W")]))
  hits = @client.identifier_hits("isbn13", "9780140328721")
  assert_equal [1, ["OL45804W"], "2026-07-31"], [hits.total, hits.records.map(&:work_key), hits.source_version[:dump_date]]
end

test "identifier_hits refuses an unknown type before any request" do
  assert_raises(ArgumentError) { @client.identifier_hits("isbn", "x") }
end
```

`stub_get`, `edition_record`, `shelf_record`, `hit_record` are helpers to add in the style the file already uses for its own stubs.

- [ ] **Step 2: Write the failing `AdminLookup` tests** (a Mocha-stubbed client)

```ruby
def not_found(body) = Exceptions::NotFoundError.new("Not found", 404, body)

test "an unknown record stays a NotFoundError" do
  client = stub(edition: nil)
  client.stubs(:edition).raises(not_found('{"detail":"unknown edition: OL999M"}'))
  assert_raises(Exceptions::NotFoundError) { AdminLookup.new(client: client).edition("OL999M") }
end

test "a 404 that is not the service's unknown reply is a missing route" do
  ['{"detail":"Not Found"}', "<html>404</html>", "", nil].each do |body|
    client = stub
    client.stubs(:edition).raises(not_found(body))
    error = assert_raises(Exceptions::RouteMissingError, body.inspect) { AdminLookup.new(client: client).edition("OL1M") }
    assert_equal 404, error.status_code
  end
end

test "RouteMissingError is not a NotFoundError" do
  refute_operator Exceptions::RouteMissingError, :<=, Exceptions::NotFoundError
end

test "every lookup passes its arguments through and returns the client's answer" do
  client = mock
  client.expects(:work).with("OL1W").returns(:work)
  client.expects(:author).with("OL1A").returns(:author)
  client.expects(:editions_page).with("OL1W", limit: 25, offset: 0, language: "eng", year: 1904).returns(:page)
  client.expects(:author_works_page).with("OL1A", limit: 25, offset: 25).returns(:shelf)
  client.expects(:identifier_hits).with("isbn13", "978").returns(:hits)
  lookup = AdminLookup.new(client: client)
  assert_equal [:work, :author, :page, :shelf, :hits], [
    lookup.work("OL1W"), lookup.author("OL1A"),
    lookup.editions_page("OL1W", limit: 25, offset: 0, language: "eng", year: 1904),
    lookup.author_works_page("OL1A", limit: 25, offset: 25), lookup.identifier_hits("isbn13", "978")
  ]
end

test "the default client has its own breaker, not the jobs' one" do
  assert_equal "books:open_library:admin", AdminLookup::BREAKER_KEY
  breaker = AdminLookup.new.send(:client).base_client.breaker
  assert_equal "books:open_library:admin", breaker.instance_variable_get(:@key)
end

test "a 200 that is not JSON surfaces as the client's ParseError" do
  # Review Focus 5: through a real Client and BaseClient, a 200 with an HTML body.
  # Stub the HTTP layer the way base_client_test.rb does and assert ParseError is raised
  # from AdminLookup#work, so the controller's 503 mapping in Task 3 covers it.
end
```

(The last test is specified by its assertion, `assert_raises(Exceptions::ParseError)`; write its stub the way `base_client_test.rb` stubs responses. If reading the breaker's key needs a reader, add `attr_reader :key` to `CircuitBreaker` instead of `instance_variable_get`.)

- [ ] **Step 3: Run and see both files fail**

Run: `bin/rails test test/lib/books/open_library/client_test.rb test/lib/books/open_library/admin_lookup_test.rb`
Expected: `NoMethodError` for the new client methods, `NameError` for `AdminLookup`.

- [ ] **Step 4: Implement** `EditionDetail`, `Listing`, the four client methods, `RouteMissingError`, `AdminLookup`

`identifier_hits` validates `type` against `IDENTIFIER_TYPES` and URL-encodes the value exactly as `identifier` does. The record-or-route check lives in `AdminLookup` (one private method wrapping each call), so it runs after `BaseClient#perform` has returned and never inside the block the breaker counts.

- [ ] **Step 5: Run and see them pass**, plus the untouched suites that prove nothing moved:

Run: `bin/rails test test/lib/books/open_library/`
Expected: all pass.

- [ ] **Step 6: Commit** — `git commit -m "Open Library client: edition, paged lists and an admin lookup with its own breaker"`

---

### Task 3: `get_open_library_record`

**Files:**
- Create (generator): `web-app/app/controllers/api/v1/admin/books/open_library_lookups_controller.rb` and its test
- Create: `web-app/app/lib/api/v1/admin/open_library_resource.rb`, `web-app/test/lib/api/v1/admin/open_library_resource_test.rb`
- Modify: `web-app/config/routes.rb` (beside `post "fetch_page"`), `web-app/config/api/v1/admin_openapi.yaml`
- Modify tests: `test/lib/mcp/admin_catalog_test.rb`, `test/lib/mcp/tool_directory_test.rb`, `test/controllers/api/mcp_admin_controller_test.rb`, `test/controllers/api/v1/admin/openapi_controller_test.rb`, `test/integration/api/v1/admin_contract_coverage_test.rb`

**Interfaces:**
- Consumes: `Ref.parse`, `Ref.url` (Task 1); `AdminLookup#work/#edition/#author`, `EditionDetail`, `Exceptions::*` (Task 2).
- Produces:
  ```ruby
  # GET /api/v1/admin/open_library/record?ref=…      operationId getOpenLibraryRecord
  # 200 {data: {type:, key:, url:, …}, meta: {source_version: "2026-11-30"}}

  module Api::V1::Admin::OpenLibraryResource
    def self.work(work) -> Hash       # type "work", key, url, title, subtitle, description,
                                      # authors: [{key, name, url}], subjects, year_evidence, popularity, redirected_from
    def self.edition(edition) -> Hash # type "edition" (omitted when listed, see Task 4), key, url, work: {key, url} | nil,
                                      # title, subtitle, publish_year, publish_date_raw, language_code, page_count, publisher,
                                      # physical_format, edition_name, series, isbn13, isbn10, oclc, lccn, asin, goodreads, redirected_from
    def self.author(author) -> Hash   # type "author", key, url, name, alternate_names, birth_year, death_year, redirected_from
    def self.dump_date(source_version) -> String | nil
  end

  # In the controller, shared by Tasks 4 and 5:
  def lookup = @lookup ||= ::Books::OpenLibrary::AdminLookup.new
  def with_service(op, kind) { … }   # runs the block; maps errors to problems; writes the one log line
  ```
  `with_service` error mapping: `Ref::Invalid` → 422 `unprocessable` with the error's message; `Exceptions::NotFoundError` → 404 `not_found`; `Exceptions::ClientError` with status 422 → 422 with the service's `detail`; every other `Exceptions::Error` (network, timeout, server, busy, parse, route missing, circuit open) → 503 `service_unavailable`, detail "The Open Library data service is unavailable. Retry shortly."
  Log line: `event=api_admin_open_library token_id=… user_id=… op=<record|editions|author_works|identifier> kind=<work|edition|author|identifier type|-> outcome=<ok|not_found|invalid|unavailable> status=<http status>`.

- [ ] **Step 1: Generate the controller**

Run: `bin/rails generate controller Api::V1::Admin::Books::OpenLibraryLookups --no-helper --no-assets --skip-routes --skip-template-engine`
Then make it inherit from `BaseController` like its neighbours, with `require_scope "books:admin:read"` inherited.

- [ ] **Step 2: Write the failing controller tests** (model the file on `fetch_pages_controller_test.rb`: `host! "dev-new.thegreatestbooks.org"`, `bearer(READ)`, `assert_api_response_conform(status:, api: :admin)`)

Stub with `::Books::OpenLibrary::AdminLookup.any_instance`. Version hash for stubs: `{source: "openlibrary", dump_date: "2026-11-30", normalizer_version: 1, pipeline_version: 1}`.

```ruby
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
  assert_equal ["edition", {key: "OL45804W", url: "https://openlibrary.org/works/OL45804W"}], [json[:data][:type], json[:data][:work]]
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
  assert_equal "author", json[:data][:type]
end

test "a missing ref is a 400 and nothing is asked of the service" do
  AdminLookup.any_instance.expects(:work).never
  get "/api/v1/admin/open_library/record", headers: bearer(READ)
  assert_api_response_conform(status: 400, api: :admin)
end

test "a ref that is not a work, edition or author is a 422" do
  ["War and Peace", "https://example.org/x", "/works/OL1M"].each do |ref|
    get_record(ref)
    assert_api_response_conform(status: 422, api: :admin)
  end
end

test "an isbn URL is a 422 that names find_open_library_by_identifier" do
  get_record("https://openlibrary.org/isbn/9780140328721")
  assert_response 422
  assert_includes json[:detail], "find_open_library_by_identifier"
end

test "a record the service does not have is a 404" do
  AdminLookup.any_instance.stubs(:work).raises(Exceptions::NotFoundError.new("Not found", 404, '{"detail":"unknown work: OL1W"}'))
  get_record("OL1W")
  assert_api_response_conform(status: 404, api: :admin)
end

test "every way the service can fail is a 503, never a 404 or a 500" do
  [Exceptions::RouteMissingError.new("x", 404, nil), Exceptions::TimeoutError.new("t"),
   Exceptions::NetworkError.new("n"), Exceptions::ServerError.new("s", 500, nil),
   Exceptions::CircuitOpenError.new("open"), Exceptions::ParseError.new("p", "<html>")].each do |error|
    AdminLookup.any_instance.stubs(:work).raises(error)
    get_record("OL1W")
    assert_api_response_conform(status: 503, api: :admin)
  end
end

test "requires the admin read scope" do
  get "/api/v1/admin/open_library/record?ref=OL1W", headers: bearer(MEMBER)
  assert_response 403
end
```

(Check the constructor arities in `exceptions.rb` and adjust the error literals to match; the list of classes is the requirement.)

- [ ] **Step 3: Write the failing resource test** — one test per method asserting the exact key set listed under Interfaces (`assert_equal %i[type key url …], OpenLibraryResource.work(work).keys`), that `edition(…)[:work]` is nil for a nil `work_key`, and `dump_date({dump_date: "2026-11-30"}) == "2026-11-30"`.

- [ ] **Step 4: Run and see them fail**

Run: `bin/rails test test/controllers/api/v1/admin/books/open_library_lookups_controller_test.rb test/lib/api/v1/admin/open_library_resource_test.rb`
Expected: routing errors and `NameError`.

- [ ] **Step 5: Add the route, the resource, the `record` action and `with_service`**

Route: `get "open_library/record", to: "open_library_lookups#record"`. The action reads `ref` with `text_param!(:ref, required: true, max_length: 2000)`, parses it, refuses `:isbn` with a 422 whose detail is "This is an ISBN link. Call find_open_library_by_identifier with type `isbn` and the value.", and dispatches on `kind`.

- [ ] **Step 6: Add the operation to `admin_openapi.yaml`**

Path `/api/v1/admin/open_library/record`, `operationId: getOpenLibraryRecord`, summary "Read an Open Library record", `security: [{bearerAuth: ["books:admin:read"]}]`, query parameter `ref` (required, string, 1 to 2000). Responses 200 (schema `AdminOpenLibraryRecord`: `data` is `oneOf` three record schemas discriminated by `type`, `meta.source_version` a string), 400, 401, 403, 404, 422, 429, 503, using the shared `components/responses` and rate-limit headers as `findByIdentifier` does. `x-mcp.description` must tell a model: it reads one work, edition or author from our copy of Open Library's monthly dump; `ref` is a key (`OL45804W`, `OL7353617M`, `OL23919A`) or the page's `openlibrary.org` URL; `meta.source_version` is the dump's date and a record added or edited since may be missing or old; tables of contents, author biographies and covers are not in it; cite the record's `url` as the source; a work does not include its editions, use `list_open_library_editions`.

- [ ] **Step 7: Update the pinned tests**

- `admin_catalog_test.rb`: tool count 116 → 117; add `get_open_library_record` to the expected name list.
- `tool_directory_test.rb`: admin entries 116 → 117.
- `mcp_admin_controller_test.rb`: add to `READ_TOOLS`; 116 → 117.
- `openapi_controller_test.rb`: add `/api/v1/admin/open_library/record` to the path list, in document order.
- `admin_contract_coverage_test.rb`: one exercise per documented status (200, 400, 401, 403, 404, 422, 429, 503), stubbing `AdminLookup.any_instance` as the controller test does; add a `stub_open_library(method, value_or_error)` helper beside `stub_fetch_page`.

- [ ] **Step 8: Run the affected suites**

Run: `bin/rails test test/controllers/api test/lib/mcp test/lib/api test/integration/api`
Expected: all pass, including `operation_scope_contract_test.rb` and `catalog_test.rb`.

- [ ] **Step 9: Commit** — `git commit -m "Admin API: read an Open Library work, edition or author"`

---

### Task 4: `list_open_library_editions` and `list_open_library_author_works`

**Files:**
- Modify: the controller, its test, `open_library_resource.rb` and its test, `config/routes.rb`, `admin_openapi.yaml`, and the five pinned tests from Task 3

**Interfaces:**
- Consumes: `AdminLookup#editions_page`, `#author_works_page`, `Listing`; `with_service`, `OpenLibraryResource.edition`, `.dump_date` (Task 3); `::Api::Page`.
- Produces:
  ```ruby
  # GET /api/v1/admin/open_library/editions?work=…&language=…&year=…&page=…&per_page=…      listOpenLibraryEditions
  # GET /api/v1/admin/open_library/author_works?author=…&page=…&per_page=…                 listOpenLibraryAuthorWorks
  # 200 {data: [...], meta: {page, per_page, total_count, total_pages, source_version, work|author: {key, url}}, links: {…}}

  OpenLibraryResource.listed_edition(edition) -> Hash   # edition's fields without type, work and redirected_from
  OpenLibraryResource.shelf_entry(entry) -> Hash        # key, url, title, readinglog_count, edition_count, ratings_count, declared_year
  ```
  Paging: validate with `::Api::Page.from_params(params, total_count: 0)` (a bad value raises `InvalidParameter`, a 400), call the service with `limit: page.per_page, offset: page.offset`, then build `::Api::Page.new(page:, per_page:, total_count: listing.total)` for `meta` and `links`. `year` is `::Api::Page.integer(params[:year], name: "year", default: nil, min: 0, max: 9999)`; `language` is `text_param!(:language, required: false, max_length: 16)`.

- [ ] **Step 1: Write the failing controller tests**

```ruby
test "a work's editions are paged, earliest first, with the total and the work" do
  AdminLookup.any_instance.expects(:editions_page)
    .with("OL52267W", limit: 50, offset: 50, language: "eng", year: 1895)
    .returns(Listing.new(records: [edition_value], total: 1146, source_version: VERSION))
  get "/api/v1/admin/open_library/editions", params: {work: "https://openlibrary.org/works/OL52267W/The_Time_Machine", language: "eng", year: 1895, page: 2}, headers: bearer(READ)
  assert_api_response_conform(status: 200, api: :admin)
  assert_equal [2, 50, 1146, 23, "2026-11-30"], json[:meta].values_at(:page, :per_page, :total_count, :total_pages, :source_version)
  assert_equal({key: "OL52267W", url: "https://openlibrary.org/works/OL52267W"}, json[:meta][:work])
  assert_equal "https://openlibrary.org/books/OL7353617M", json[:data].first[:url]
  assert_includes json[:links][:next], "work=OL52267W"
end

test "filters are sent only when given" do
  AdminLookup.any_instance.expects(:editions_page).with("OL1W", limit: 50, offset: 0, language: nil, year: nil)
    .returns(Listing.new(records: [], total: 0, source_version: VERSION))
  get "/api/v1/admin/open_library/editions", params: {work: "OL1W"}, headers: bearer(READ)
  assert_api_response_conform(status: 200, api: :admin)
  assert_equal [], json[:data]
end

test "work must be a work" do
  ["OL1M", "OL1A", "https://openlibrary.org/isbn/1"].each do |ref|
    get "/api/v1/admin/open_library/editions", params: {work: ref}, headers: bearer(READ)
    assert_api_response_conform(status: 422, api: :admin)
  end
end

test "bad paging and a bad year are 400s that never reach the service" do
  AdminLookup.any_instance.expects(:editions_page).never
  [{per_page: 101}, {page: 0}, {year: "189x"}, {year: 10000}].each do |extra|
    get "/api/v1/admin/open_library/editions", params: {work: "OL1W"}.merge(extra), headers: bearer(READ)
    assert_api_response_conform(status: 400, api: :admin)
  end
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
  AdminLookup.any_instance.expects(:author_works_page).with("OL23919A", limit: 10, offset: 0)
    .returns(Listing.new(records: [shelf_value], total: 312, source_version: VERSION))
  get "/api/v1/admin/open_library/author_works", params: {author: "OL23919A", per_page: 10}, headers: bearer(READ)
  assert_api_response_conform(status: 200, api: :admin)
  assert_equal [312, 32], json[:meta].values_at(:total_count, :total_pages)
  assert_equal "https://openlibrary.org/works/OL45804W", json[:data].first[:url]
  assert_equal "OL23919A", json[:meta][:author][:key]
end

test "author must be an author" do
  get "/api/v1/admin/open_library/author_works", params: {author: "OL1W"}, headers: bearer(READ)
  assert_api_response_conform(status: 422, api: :admin)
end
```

- [ ] **Step 2: Run and see them fail** (routing errors).

- [ ] **Step 3: Implement the two actions, the two resource methods and the routes**

Routes: `get "open_library/editions", to: "open_library_lookups#editions"` and `get "open_library/author_works", to: "open_library_lookups#author_works"`. `links` carry the normalised key and the filters given (`query: {work: key, language:, year:}.compact`).

- [ ] **Step 4: Add both operations to `admin_openapi.yaml`**

Summaries "List an Open Library work's editions" and "List an Open Library author's works". Parameters as above plus the document's shared `page` and `per_page` parameters. Responses 200, 400, 401, 403, 404, 422, 429, 503; 200 uses `PaginationMeta` and `PaginationLinks` with `source_version` and `work` or `author` added to `meta`. `x-mcp.description` for editions must say: editions come earliest first, so the first page holds the earliest publication; a famous work can have over a thousand editions, so filter with `language` (the stored code, such as `eng`) or `year` rather than paging through them; each edition carries its ISBNs and other identifiers; plus the dump-date and cite-the-`url` sentences from Task 3. For author works: ordered by how many readers logged the work, then edition count; the counts are Open Library's; one author key can mix several people, so check the titles.

- [ ] **Step 5: Update the pinned tests** — counts 117 → 119, both names in the catalog list and `READ_TOOLS`, both paths in `openapi_controller_test.rb`, and an exercise for every documented status of both operations in `admin_contract_coverage_test.rb`.

- [ ] **Step 6: Run** `bin/rails test test/controllers/api test/lib/mcp test/lib/api test/integration/api` — all pass.

- [ ] **Step 7: Commit** — `git commit -m "Admin API: page an Open Library work's editions and an author's works"`

---

### Task 5: `find_open_library_by_identifier`

**Files:**
- Modify: the controller and its test, `open_library_resource.rb` and its test, `config/routes.rb`, `admin_openapi.yaml`, the five pinned tests

**Interfaces:**
- Consumes: `AdminLookup#identifier_hits`, `IdentifierHit`, `with_service`.
- Produces:
  ```ruby
  # GET /api/v1/admin/open_library/identifier?type=…&value=…      findOpenLibraryByIdentifier
  # 200 {data: [{work: {key, url}, redirected_from: [...], editions: [{key, url}], id_type:, value:}], meta: {source_version:}}
  TYPES = %w[isbn isbn13 isbn10 oclc lccn asin goodreads].freeze
  OpenLibraryResource.identifier_hit(hit) -> Hash
  ```
  `type` through `enum_param!(:type, TYPES)`, required (absent raises `InvalidParameter`, "type is required", as `IdentifiersController#lookup` does). `value` through `text_param!(:value, required: true, max_length: 255)`. For `isbn`: remove spaces and hyphens, upcase; 10 characters → `isbn10`, 13 → `isbn13`, anything else → 422 "value is not a 10- or 13-character ISBN" without calling the service.

- [ ] **Step 1: Write the failing controller tests**

```ruby
test "isbn picks isbn13 or isbn10 by the cleaned value's length" do
  {"978-0-14-032872-1" => ["isbn13", "9780140328721"], "0 14 032872 x" => ["isbn10", "014032872X"]}.each do |value, (type, clean)|
    AdminLookup.any_instance.expects(:identifier_hits).with(type, clean).returns(Listing.new(records: [hit_value], total: 1, source_version: VERSION))
    get "/api/v1/admin/open_library/identifier", params: {type: "isbn", value: value}, headers: bearer(READ)
    assert_api_response_conform(status: 200, api: :admin)
  end
end

test "an isbn that is neither 10 nor 13 characters is a 422 and never reaches the service" do
  AdminLookup.any_instance.expects(:identifier_hits).never
  ["123456789", "97801403287210", "x"].each do |value|
    get "/api/v1/admin/open_library/identifier", params: {type: "isbn", value: value}, headers: bearer(READ)
    assert_api_response_conform(status: 422, api: :admin)
  end
end

test "the six service types pass through with the value as sent" do
  %w[isbn13 isbn10 oclc lccn asin goodreads].each do |type|
    AdminLookup.any_instance.expects(:identifier_hits).with(type, "12345").returns(Listing.new(records: [], total: 0, source_version: VERSION))
    get "/api/v1/admin/open_library/identifier", params: {type: type, value: " 12345 "}, headers: bearer(READ)
    assert_response 200
  end
end

test "a hit lists the work and the editions that carry the identifier, with urls" do
  AdminLookup.any_instance.stubs(:identifier_hits).returns(Listing.new(records: [hit_value], total: 1, source_version: VERSION))
  get "/api/v1/admin/open_library/identifier", params: {type: "isbn13", value: "9780140328721"}, headers: bearer(READ)
  hit = json[:data].first
  assert_equal({key: "OL45804W", url: "https://openlibrary.org/works/OL45804W"}, hit[:work])
  assert_equal "https://openlibrary.org/books/OL7353617M", hit[:editions].first[:url]
  assert_equal "2026-11-30", json[:meta][:source_version]
end

test "an identifier on no work is a 200 with an empty list" do
  AdminLookup.any_instance.stubs(:identifier_hits).returns(Listing.new(records: [], total: 0, source_version: VERSION))
  get "/api/v1/admin/open_library/identifier", params: {type: "oclc", value: "1"}, headers: bearer(READ)
  assert_api_response_conform(status: 200, api: :admin)
  assert_equal [], json[:data]
end

test "a missing or unknown type and a missing value are 400s" do
  [{value: "1"}, {type: "ean", value: "1"}, {type: "oclc"}].each do |params|
    get "/api/v1/admin/open_library/identifier", params: params, headers: bearer(READ)
    assert_api_response_conform(status: 400, api: :admin)
  end
end

test "a value the service rejects for its type is a 422 carrying the service's detail" do
  AdminLookup.any_instance.stubs(:identifier_hits).raises(Exceptions::ClientError.new("Client error: 422", 422, %({"detail":"'abc' is not a valid isbn13 identifier"})))
  get "/api/v1/admin/open_library/identifier", params: {type: "isbn13", value: "abc"}, headers: bearer(READ)
  assert_api_response_conform(status: 422, api: :admin)
  assert_includes json[:detail], "not a valid isbn13"
end

test "an unreachable service is a 503" do
  AdminLookup.any_instance.stubs(:identifier_hits).raises(Exceptions::TimeoutError.new("t"))
  get "/api/v1/admin/open_library/identifier", params: {type: "oclc", value: "1"}, headers: bearer(READ)
  assert_api_response_conform(status: 503, api: :admin)
end
```

- [ ] **Step 2: Run and see them fail.**

- [ ] **Step 3: Implement the action, `identifier_hit`, the route** (`get "open_library/identifier", to: "open_library_lookups#identifier"`).

- [ ] **Step 4: Add the operation to `admin_openapi.yaml`**

Summary "Find Open Library works by identifier". Responses 200, 400, 401, 403, 422, 429, 503 (no 404). `x-mcp.description` must say: finds Open Library's works and editions for an ISBN, OCLC number, LCCN, ASIN or Goodreads id; `type` `isbn` accepts either length, with or without hyphens; an empty list means our copy has no edition with it; more than one work is normal, since editions of different works sometimes share an identifier, so read each before choosing; to find who holds an identifier in **our** catalogue use `find_by_identifier` instead; plus the dump-date and cite-the-`url` sentences.

- [ ] **Step 5: Update the pinned tests** — counts 119 → 120, the name, the path, an exercise per documented status.

Also add to `test/lib/mcp/catalog_test.rb` (the public catalogue's test):

```ruby
test "the Open Library lookup tools are admin only" do
  public_names = Mcp::Catalog.for(document: :public, domain: :books).operations.map(&:tool_name)
  assert_empty public_names.grep(/open_library/)
  admin_names = Mcp::Catalog.for(document: :admin, domain: :books).operations.map(&:tool_name)
  assert_equal %w[find_open_library_by_identifier get_open_library_record list_open_library_author_works list_open_library_editions],
    admin_names.grep(/open_library/).sort
end
```

(Use whichever reader that file already uses for an operation's tool name.) The existing public counts in `catalog_test.rb` and `tool_directory_test.rb` (47 and 48) must not change.

- [ ] **Step 6: Run** `bin/rails test test/controllers/api test/lib/mcp test/lib/api test/integration/api` — all pass.

- [ ] **Step 7: Commit** — `git commit -m "Admin API: find Open Library works by identifier"`

---

### Task 6: `fetch_page` refuses `openlibrary.org`

**Files:**
- Modify: `web-app/app/controllers/api/v1/admin/books/fetch_pages_controller.rb`, `web-app/config/api/v1/admin_openapi.yaml` (the `fetchPage` operation's two descriptions)
- Test: `web-app/test/controllers/api/v1/admin/books/fetch_pages_controller_test.rb`

**Interfaces:**
- Consumes: `::Books::OpenLibrary::Ref.host?`, `Ref.parse`, `Ref::Invalid` (Task 1).

- [ ] **Step 1: Write the failing tests**

```ruby
test "openlibrary.org is refused without calling the fetcher, and the refusal names the tool" do
  PageFetcher::Client.any_instance.expects(:fetch).never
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
```

- [ ] **Step 2: Run and see them fail** (the fetcher is called).

- [ ] **Step 3: Implement the refusal**

After `http_host` succeeds and before `fetch`: when `Ref.host?(host)`, log with outcome `refused_host` and status 422, and render `unprocessable` with one of three details, each ending with the same fallback sentence:

- work, edition or author URL: "fetch_page does not fetch openlibrary.org. Call get_open_library_record with this URL as `ref`."
- `/isbn/<value>`: "fetch_page does not fetch openlibrary.org. Call find_open_library_by_identifier with type `isbn` and value `<value>`."
- anything else (`Ref::Invalid`): "fetch_page does not fetch openlibrary.org. Use get_open_library_record, list_open_library_editions, list_open_library_author_works or find_open_library_by_identifier."
- fallback, appended to all three: " For anything the tools do not hold (a cover, a table of contents, a biography, a recent edit), open the page with your own web search."

- [ ] **Step 4: Add one sentence to both `fetchPage` descriptions in `admin_openapi.yaml`**: it does not fetch `openlibrary.org` (a 422); use the Open Library tools for that.

- [ ] **Step 5: Run** `bin/rails test test/controllers/api/v1/admin/books/fetch_pages_controller_test.rb test/lib/mcp test/integration/api` — all pass.

- [ ] **Step 6: Commit** — `git commit -m "fetch_page: refuse openlibrary.org and point at the Open Library tools"`

---

### Task 7: Prompts, instructions and docs

**Files:**
- Modify: `web-app/config/mcp/books/prompts/_page_reading_rule.md.erb`, `corrections.md.erb`, `book_submissions.md.erb`, `enrichment/cover.md.erb`, `web-app/config/mcp/books/admin_instructions.md`
- Modify (only if it tells agents to read web pages): `web-app/config/mcp/books/prompts/series.md.erb`
- Test: `web-app/test/lib/services/agent_prompts_test.rb`, `web-app/test/lib/mcp/sites/books_test.rb`
- Modify: `docs/features/mcp-server.md`, `docs/features/open-library-data-service.md`, `docs/features/page-fetcher-service.md` (only if it describes `fetch_page` by host), `docs/manifest.yml`

**Interfaces:**
- Produces: `Services::AgentPrompts.open_library_rule` (a class method beside `page_rule`), returning the one-line rule, so the two prompts that do not include the page rule and the tests share one text.

The rule's content (wording is the implementer's, one line, plain sentences, no em dashes): read Open Library works, editions and authors with `get_open_library_record` (it takes a key or the page's URL), `list_open_library_editions`, `list_open_library_author_works` and `find_open_library_by_identifier`; cite the record's `url` as the source; `fetch_page` refuses openlibrary.org, and do not request it with shell commands either; those tools read a monthly copy, so for anything they do not hold, open the page with your own web search.

- [ ] **Step 1: Write the failing tests**

In `agent_prompts_test.rb`:

```ruby
test "the open library rule names the four tools, the citation, the refusal and the fallback, on one line" do
  rule = AgentPrompts.open_library_rule
  %w[get_open_library_record list_open_library_editions list_open_library_author_works find_open_library_by_identifier fetch_page].each { |tool| assert_match(/\b#{tool}\b/, rule) }
  assert_includes rule, "url"
  assert_includes rule, "your own web search"
  refute_includes rule, "\n"
  tools = Mcp::Catalog.for(document: :admin, domain: :books).tools.map(&:name)   # use the same catalogue lookup the page-rule test already uses
  rule.scan(/\b[a-z]+(?:_[a-z]+)+\b/).each { |name| assert_includes tools, name if name.include?("open_library") }
end

test "the page rule carries the open library rule" do
  assert_includes AgentPrompts.page_rule, AgentPrompts.open_library_rule
end

test "the corrections and book submissions prompts carry the open library rule once" do
  # render each the way this file already renders them
  [corrections_prompt, book_submissions_prompt].each { |prompt| assert_equal 1, prompt.scan(AgentPrompts.open_library_rule).size }
end

test "the cover prompt sends agents to the Open Library page through their own web search" do
  prompt = AgentPrompts.for_enrichment(cover_type)   # as the file already builds it
  refute_match(/the Goodreads and Open Library pages/, prompt)
  assert_match(/Open Library[^.]*your own web search/, prompt)
end
```

The existing test "every prompt that sends the agent to the web says to read a page … with fetch_page" asserts the page rule appears exactly once per prompt; it must still pass.

In `books_test.rb`:

```ruby
test "the admin instructions name the open library tools and stay one paragraph" do
  text = Mcp::Sites::Books.instructions(:admin)
  assert_includes text, "get_open_library_record"
  assert_includes text, "openlibrary.org"
  assert_not_includes text, "\n"
end
```

- [ ] **Step 2: Run and see them fail.**

- [ ] **Step 3: Edit the prompt files**

- Add a partial `_open_library_rule.md.erb` holding the rule, and `AgentPrompts.open_library_rule = render_partial("open_library_rule").strip`.
- `_page_reading_rule.md.erb`: append the rule on the same line (render the partial inline or interpolate it from `AgentPrompts`; the page rule must stay one line).
- `corrections.md.erb` and `book_submissions.md.erb`: where each says to read a web page with `fetch_page`, add the rule. Pass it in as a local the way `page_rule` is passed to the other prompts.
- `enrichment/cover.md.erb` line 29: the identifiers step names the Goodreads page, then says to open the Open Library page with the agent's own web search because the Open Library tools hold no covers.
- `admin_instructions.md`: add the rule's content as sentences in the existing single paragraph.

- [ ] **Step 4: Update the docs**

- `docs/features/mcp-server.md`: an "Open Library tools" section (the four tools, what each answers, `AdminLookup` and its breaker, the 404 rule, the dump date in `meta`, `url` for citations); the `fetch_page` refusal; correct the admin tool count to 120 wherever the doc states one.
- `docs/features/open-library-data-service.md`, "Rails client": the new client methods, `AdminLookup`, the admin breaker key, and that admin API calls are now a caller.
- `docs/features/open-library-data-service.md`, "Edition and paged lookups": the cost figures there understate the paged routes. They were taken from narrower test queries; each paged call is really three full scans (the count, the page, then the identifiers of the page's editions). Replace the paragraph that sums the rows with the measured whole-route figures: on the development machine, idle, 8 threads, 2026-09-30 artifact, an editions page of `OL52267W` takes 1.8 to 2.8 s (count 0.2 to 0.5 s, page 0.8 to 1.4 s, identifiers 0.75 to 1.0 s) and an author-works page of `OL13066A` 1.5 to 2.1 s (count 0.4 to 0.5 s, page 1.1 to 1.6 s); on the `ol` VM on 2026-12-30, 2026-11-30 artifact, while an import was running searches, the three figures in "Depends on" at the top of this plan. Say that rewriting the work filter as a literal key list made no difference and that getting the count from a window function was slower (about 5 s), so the remaining cost is the unsorted tables. Keep the per-part rows only if they are labelled as parts measured on narrower queries; otherwise remove them.
- `docs/manifest.yml`: update the summaries of the docs whose scope changed.

- [ ] **Step 5: Run the whole suite and the linter**

Run: `bin/rails test` then `bundle exec standardrb`
Expected: green; no new warning lines in the test output.

- [ ] **Step 6: Commit** — `git commit -m "Agents: read Open Library through the lookup tools"`

---

## After the tasks

1. Whole-branch review (superpowers:requesting-code-review), then ask Shane before pushing and opening the PR.
2. After the deploy, read one queue run's log under `~/queue-runner/runs/`: it should show calls to the four tools, and every `fetch_page` call naming `openlibrary.org` should have come back 422 with no fetcher request.
3. Update `open-library-agent-tools` in memory, then start the capacity and search design.
