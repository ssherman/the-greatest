# Open Library lookup tools for agents

Date: 2026-12-29
Status: approved 2026-12-29 and built. Part 1 (the service routes) merged as PR #683; part 2 (the Rails tools) is this branch. See "As built" at the end.

## Intent

The books agent queues check titles, authors, years and identifiers against Open Library. Today an
agent has two ways to read it: its own web search, and `fetch_page`, which loads the live page
through our page fetcher. Reading Open Library pages through `fetch_page` is unreliable: in the
queue-runner logs for 2026-12-22 to 2026-12-29 most of those calls ended in an error from the
fetcher, against about 5% for other sites, and agents spend turns retrying them.

We already hold the same records. The Open Library data service (`data-sources/`,
`docs/features/open-library-data-service.md`) serves works, editions, authors and identifiers from
the monthly dump, and Rails has a typed client for it (`Books::OpenLibrary::Client`). Nothing
exposes it to agents: the admin MCP server has no Open Library tool, and the prompts say only to
check Open Library "by your own web search".

This change gives agents lookup tools over our own copy and stops `fetch_page` from requesting
`openlibrary.org`.

What agents asked `fetch_page` for in that week, by kind of page:

| Page | Share of calls | Covered by |
|---|---:|---|
| work (`/works/OL…W`, page or `.json`) | 58% | work lookup, editions list |
| edition (`/books/OL…M`) | 16% | edition lookup (new service route) |
| author (`/authors/OL…A`) | 16% | author lookup, author's works |
| ISBN (`/isbn/…`) | 7% | identifier lookup |
| search | 1% | not covered here (see Non-goals) |
| other (series, publishers, …) | 2% | not covered |

## Goals

1. An agent can read an Open Library work, edition or author by key, list a work's editions, list
   an author's works, and find works by ISBN, OCLC, LCCN, ASIN or Goodreads id, through admin MCP
   tools that answer from our own service.
2. `fetch_page` never sends a request to `openlibrary.org`. It refuses at once and says which tool
   to call.
3. Agents are told about both in the prompts and in the tool descriptions, so they reach for the
   tools first and do not learn about them from a refusal.
4. Every answer says which dump it came from, so an agent knows the data is a monthly copy.

## Non-goals

- **A search tool** (title and author to candidate works). `/resolve` is the only search the service
  has, and it is over capacity: in the 24 hours to 2026-12-30 03:00 UTC it refused 10,499 of 14,463
  calls as busy. Search, and the capacity work it depends on, is the next design, started straight
  after this one. Until then agents find Open Library keys through their own web search (its results
  carry `openlibrary.org` URLs, which the lookup tool accepts) and through identifiers.
- **Data the dump-derived tables do not hold:** tables of contents, author biographies, cover
  images, reading lists, and anything edited since the dump. An agent that needs one of those opens
  the page with its own web search.
- **Changing the service's capacity settings or the `ol` VM.** Next design.
- **A network rule in the queue-runner containers.** Agents occasionally request a page with a
  shell command instead of a tool. The prompt line covers that; a network rule is not worth its
  upkeep.
- **Public API or member MCP tools.** These are admin tools only.

## Anti-goals

- An agent must never be told a record does not exist when the truth is that we could not look. A
  missing record and an unreachable service are different answers (404 against 503), including in
  the minutes between a deploy of Rails and a deploy of the service.
- The refusal must not strand an agent. Its message names the tool to call and what to do when the
  tool cannot answer.
- Existing callers of the service must see no change. `Books::OpenLibrary::Client#editions` is used
  by the verification and Goodreads rebuild jobs and returns every edition of a work; that stays.

## Constraints

- **Tools are generated from the admin OpenAPI document.** An operation in
  `web-app/config/api/v1/admin_openapi.yaml` with an `x-mcp` block becomes one tool
  (`docs/features/mcp-server.md`, "Adding a tool"). The API operation comes first; the tool is its
  description.
- **Controllers come from the Rails generator**, and live in `Api::V1::Admin::Books`. Do not name a
  module or controller namespace `OpenLibrary` inside it: constant lookup would then find it before
  `::Books::OpenLibrary`. Use flat controller names and write `::Books::OpenLibrary::Client` in full.
- **The service's four boundaries hold**, with one of them reworded. It still never writes to Rails,
  holds nothing a dump cannot rebuild, and serves no covers or public search. "Never on a public
  request path, background and import jobs only" becomes: never on a public request path; background
  jobs and admin API calls only, behind the client's timeouts and circuit breaker.
- **The service has no index.** A lookup is fast only where a table is sorted by the looked-up
  column (`openlibrary/pipeline/sort_order.py`). `editions` and `identifiers` are not sorted by
  edition key. Measured on the 2026-09-30 artifact on the development machine, 8 threads, idle: one
  edition by key 0.07 to 0.22 s; the identifiers of one edition 0.3 to 0.6 s; the identifiers of 25
  editions 0.8 s; a filtered page of a 1,146-edition work 0.3 s. These are full column scans. They
  are acceptable for an agent's call and will be slower while `/resolve` holds the threads. Making
  them sorted lookups belongs to the capacity design.
- **Edition lists are long for the books this site ranks.** The median work has one edition and the
  99th percentile six, but 1,003 works have more than 200 (The Time Machine, `OL52267W`, has 1,146).
  A tool answer must be paged.
- **The repository is public.** Describe what the code does. Keep reasoning about another site's
  terms or blocking out of committed files.
- **No model or schema change**, so no migration and no annotation run. **No user-facing page**, so
  no Playwright test.

## Approaches

**A. Lookup tools over our own service, and `fetch_page` refuses `openlibrary.org` (chosen).**
Four read-only admin tools answer from the dump-derived tables. Ends the failed fetches, needs
three small service routes, and is independent of the service's search capacity. Its cost is staleness (up to about five weeks behind the live site) and the fields
the dump tables lack.

**B. Lookup tools and a search tool together, with the capacity work.** Complete in one step, but
it puts a tool in front of agents that the service would refuse three times in four, or it holds
the simple fix until the VM and service sizing are measured and changed. Shane chose to ship the
lookups first and brainstorm capacity next.

**C. Keep fetching the live site** (its `.json` URLs only). Rejected: the `.json` endpoints cover less than our own tables, and it keeps a dependency on
a live site for data we already hold.

## Design

### 1. Service: three new routes (`data-sources/src/openlibrary/api/retrieval.py`)

**`GET /editions/{edition_key}`**, key pattern `OL<digits>M`. Returns `Envelope[EditionDetail]`:
every `EditionRecord` field, plus `work` and `redirected_from`.

- `work` is the edition's work as a `SourceKey`, resolved through `redirects` to the terminal work
  the same way `/works/{work_key}/editions` resolves the other direction, and null when the edition
  row has no work.
- **Edition keys are redirected too.** The artifact holds about 116,000 edition redirects
  (`pipeline/redirects.py`). A requested key that was merged into another edition answers with the
  edition it merged into, and `redirected_from` lists the requested key, as works and authors do.
  The existing redirect helpers cannot be reused unchanged: `_ENTITIES` is `("work", "author")`,
  and `is_dangling` is NULL for edition rows, so a `NOT is_dangling` filter drops every one of
  them. The edition lookup filters on `NOT is_cycle` only and then checks that the terminal edition
  exists; a redirect to an edition the artifact does not hold (78 measured) is the same 404 as an
  unknown key.
- An unknown edition is `404 {"detail": "unknown edition: <key>"}`, matching the existing
  `unknown work:` and `unknown author:` replies. A malformed key is FastAPI's 422.

**`GET /works/{work_key}/editions/page`**, query `limit` (1 to 100, default 25), `offset` (default
0), `language` (optional, the stored `language_code`, such as `eng`), `year` (optional,
`publish_year` exactly). Returns `Envelope[EditionPage]`: `total` (editions matching the filters,
before paging) and `editions` (a list of `EditionRecord` with identifiers, as the unpaged route
returns them). Order is the unpaged route's: `publish_year NULLS LAST, edition_key`, so the first
page holds the earliest editions. Redirect handling is the unpaged route's (editions filed under a
key that merged into this work are included). An unknown work is the existing 404. The page is
selected first and identifiers are joined for that page only.

**`GET /authors/{author_key}/works/page`**, query `limit` (1 to 100, default 25) and `offset`.
Returns `Envelope[ShelfPage]`: `total` (the author's works) and `works` (a list of `ShelfEntry`, in
the existing shelf route's order). The existing `/authors/{author_key}/works` returns a bare list
with no total, and the admin API's paging needs one (`Api::Page.from_params(params, total_count:)`),
so the tool gets its own paged route as editions do. Redirects and the unknown-author 404 are the
existing route's.

`GET /works/{work_key}/editions` and `GET /authors/{author_key}/works` are unchanged.

None of the three takes a resolve slot. All three are tested in `data-sources/tests/openlibrary/` beside
`test_api_retrieval.py`, including: an edition whose work was redirected; an edition with no work;
an unknown and a malformed key; `total` under each filter; a page past the end (empty `editions`,
correct `total`); order across pages; the unpaged routes' responses for the same work and author
being unchanged; an edition key that redirects to another edition; one whose redirect ends at an
edition the artifact lacks; and an author-works page with its total.

### 2. Rails client (`web-app/app/lib/books/open_library/`)

New methods, each returning its records together with the envelope's `source_version`:
`edition(key)`, `editions_page(key, limit:, offset:, language: nil, year: nil)`,
`author_works_page(key, limit:, offset:)`, and an identifier lookup that keeps the version.

The existing `Client#author_works` and `Client#identifier` unwrap `data` and drop the envelope's
`source_version`, and `identifier` has many import and verification callers, so neither changes its
return type; the tools use the new methods. `Client#work` and `Client#author` already carry the
version. `Client#editions` and `Edition.from_record` keep working unchanged. Whether `edition`
extends the existing `Edition` value or adds a small new one is the builder's call.

**A breaker of their own.** The admin lookups build their client with a separate circuit breaker
(`CircuitBreaker.new(key: "books:open_library:admin", …)`, same threshold and cooldown) rather than
the default `books:open_library` one the import and verification jobs share. An agent's lookup that
times out while `/resolve` holds the service's threads then cannot open the breaker those jobs
depend on, and an open jobs breaker does not turn agents away from a service that is answering.

**Telling "no such record" from "no such route".** The service answers a missing record with a
`detail` that starts `unknown `. An older service build that lacks a route answers FastAPI's
`{"detail": "Not Found"}`. The client (or the controllers through it) treats only the first as not
found; any other 404 is a service failure. This is what keeps the anti-goal during a deploy. The
base client deliberately handles a 404 outside the block the breaker counts
(`base_client.rb`, `perform`); the new check stays outside it too, so a route that is not deployed
yet is reported as a failure to the caller without counting against any breaker.

### 3. Admin API operations and their tools

All four are `GET`, `x-domain: books`, scope `books:admin:read`, in `admin_openapi.yaml` with
`x-mcp` blocks. Response bodies follow the admin API's existing shape (`data`, and `meta` where
there is paging), and every one carries `meta.source_version`, the dump date the service reports.
Lists use the admin API's existing paging (`Api::Page`: `page` and `per_page`, `meta.total_count`
and `meta.total_pages`; the catalogue already renames `per_page` to `limit` for tools); the
controller converts to the service's `limit` and `offset`. Page size is `Api::Page`'s default and
cap unless the builder finds a reason to lower the default for these two lists.

Every record carries `url`, its canonical page: `https://openlibrary.org/works/<key>`,
`/books/<key>` or `/authors/<key>`. The queues require http(s) sources for what an agent changes
(`sources` on enrichment answers, submission decisions and corrections), and a tool result has no
address of its own. The agent cites `url`. `DataImporters::Books::Book::Providers::OpenLibrary`
already records the same form as `source_url`.

| Tool | Arguments | Answers |
|---|---|---|
| `get_open_library_record` | `ref` | One work, edition or author. `data.type` says which. |
| `list_open_library_editions` | `work`, `language?`, `year?`, paging | A page of a work's editions, earliest first, with the total. |
| `list_open_library_author_works` | `author`, paging | A page of an author's works with edition, reading-log and rating counts. |
| `find_open_library_by_identifier` | `type`, `value` | The works an identifier belongs to, each with the editions that carry it. |

**`ref`, `work` and `author` accept a key or a URL.** A bare key (`OL45804W`, `OL7353617M`,
`OL23919A`), a path (`/works/OL45804W`), or an `openlibrary.org` URL of a work, edition (`/books/`)
or author page, with or without a title slug, `.json`, query string or fragment. Parsing is one
small shared object, so the three tools and the `fetch_page` refusal agree on what a URL means.
`work` must resolve to a work key and `author` to an author key. Anything else is a 422 that says
what was expected; an `/isbn/…` URL given as `ref` gets a 422 naming
`find_open_library_by_identifier`. Keys travel as query parameters, not path segments, so a pasted
URL needs no escaping.

**`get_open_library_record` fields.** Work: key, title, subtitle, description, authors (key and
name), subjects, year evidence, popularity counts, `redirected_from`. Edition: key, work key,
title, subtitle, publish year and raw date, language code, page count, publisher, format, edition
name, series, and its ISBN-13, ISBN-10, OCLC, LCCN, ASIN and Goodreads ids. Author: key, name,
alternate names, birth and death year, `redirected_from`. When the requested key was merged into
another, the answer is the record it merged into, and `redirected_from` shows the old key.

**`find_open_library_by_identifier`.** `type` is one of the service's six (`isbn13`, `isbn10`,
`oclc`, `lccn`, `asin`, `goodreads`) or `isbn`, which the controller turns into `isbn10` or
`isbn13` by the value's length once hyphens and spaces are removed. An identifier on no work is a
200 with an empty list, not a 404. More than one work is a normal answer (the table is
deliberately not unique on value), and the tool description says so.

**Errors.** They follow the admin API's existing split.

- 400: a missing required parameter, a paging value out of bounds, or a `type` outside the allowed
  list (`Api::ErrorRendering`, `Api::Page`, `enum_param!`, as `find_by_identifier` already answers).
- 422: a `ref`, `work` or `author` that cannot be read as what the operation expects, or an `isbn`
  value that is neither 10 nor 13 characters, refused before any call to the service; and the service's own 422 for an identifier value that is
  not valid for its type, passed through with its detail. Identifier values are validated by the
  service (`_normalize_identifier_value`), not a second time in Rails.
- 404: a record the service does not have.
- 503 `service_unavailable`, "The Open Library data service is unavailable. Retry shortly.": the
  service unreachable, timing out, answering 5xx, missing the route, or the admin breaker open.

**Logging.** One line per call, as `fetch_page` does: token id, user id, operation, the kind of
key, outcome and status. A `ref` is a public Open Library key or URL and carries nothing secret, so
the parameter filter is not extended for it.

**Tool descriptions** are written for a model and must each say: that the data is our copy of Open
Library's monthly dump and `meta.source_version` is its date; that a record added or edited after
that date may be missing or old; that tables of contents, author biographies and covers are not in
it; and which neighbouring tool to use (`list_open_library_editions` rather than expecting editions
inside a work; `find_by_identifier` for our own catalogue against `find_open_library_by_identifier`
for Open Library's).

### 4. `fetch_page` refuses `openlibrary.org`

In `Api::V1::Admin::Books::FetchPagesController`, after the URL is validated and before the fetcher
is called: when the host is `openlibrary.org` or `www.openlibrary.org` (case-insensitive), answer
422 `unprocessable` and do not call the fetcher. Other hosts under that domain
(`covers.openlibrary.org`, `blog.openlibrary.org`, `docs.openlibrary.org`) are fetched as before.

The `detail` depends on the URL, and every form ends with the same fallback: "For anything
the tools do not hold (a cover, a table of contents, a biography, a recent edit), open the page
with your own web search."

- a work, edition or author URL: "fetch_page does not fetch openlibrary.org. Call
  get_open_library_record with this URL as `ref`."
- an `/isbn/<value>` URL: the same first sentence, then "Call find_open_library_by_identifier with
  type `isbn` and value `<value>`."
- anything else: the same first sentence, then the four tool names.

It is logged with the existing line and a new outcome, `refused_host`. The operation's `description`
and `x-mcp.description` in `admin_openapi.yaml` gain a sentence saying so.

### 5. Prompts and instructions

The rule, wherever it goes: read Open Library works, editions and authors with the Open Library
tools (`get_open_library_record` takes a key or the page's URL) and cite the record's `url` as the
source; `fetch_page` refuses `openlibrary.org`, and do not request it with shell commands either;
the tools read a monthly copy, so use your own web search for anything they do not hold.

- `web-app/config/mcp/books/prompts/_page_reading_rule.md.erb` gains it. The partial must stay on
  one line (`test/lib/services/agent_prompts_test.rb`).
- **Three queue prompts do not include that partial**: `corrections.md.erb`,
  `book_submissions.md.erb` and `series.md.erb`. The first two name Open Library as a source and
  say "To read a web page, use fetch_page, then your own web search", so they get the rule
  directly. `series.md.erb` gets it only if it tells agents to read web pages.
- `enrichment/cover.md.erb` tells agents to try "the Goodreads and Open Library pages" for a cover.
  The tools hold no cover data, so that line says to open the Open Library page with the agent's
  own web search.
- `web-app/config/mcp/books/admin_instructions.md` gains the rule as sentences in its existing
  paragraph, for clients that never see a queue prompt. The file must stay one paragraph with no
  newline (`test/lib/mcp/sites/books_test.rb`).

The tests that pin these texts are updated to pin the new rule.

### 6. Tests

- **Service:** as listed in section 1.
- **Client:** `edition` and `editions_page` against stubbed responses, and the two kinds of 404.
- **Controllers** (behaviour only: status, params, no copy): each operation's success shape; the
  key and URL forms `ref`, `work` and `author` accept; the wrong kind of key for `work` and
  `author`; `isbn` choosing `isbn10` or `isbn13`; an empty identifier result being 200; paging
  bounds; 404, 422 and 503 mapping, including the no-such-route 404 becoming 503; scope
  enforcement. The service is stubbed (Mocha).
- **`fetch_page`:** `openlibrary.org` and `www.openlibrary.org` are refused without the fetcher
  being called; `covers.openlibrary.org` and an unrelated host still reach it.
- **MCP and the API contract:** the pinned lists in `test/lib/mcp/admin_catalog_test.rb`, the tool
  count in `test/lib/mcp/tool_directory_test.rb`, the scope tiers in
  `test/controllers/api/mcp_admin_controller_test.rb`,
  `test/integration/api/v1/operation_scope_contract_test.rb`,
  `test/integration/api/v1/admin_contract_coverage_test.rb` (an exercise for every documented
  status of each new operation), and the path list pinned in
  `test/controllers/api/v1/admin/openapi_controller_test.rb`.

### 7. Documentation

- `docs/features/open-library-data-service.md`: the three routes, their measured cost, and the
  reworded boundary.
- `docs/features/mcp-server.md`: an "Open Library tools" section, the tool count, and the
  `fetch_page` refusal.
- `docs/features/page-fetcher-service.md` only if it describes `fetch_page`'s behaviour by host.
- `docs/manifest.yml` summaries for any of those whose scope changed.

### 8. Shipping

Two pull requests, both from `main`, the second opened after the first has merged and deployed:

1. **Service:** the three routes, their tests, and the service doc. The home server picks `main` up
   by itself. Before the second PR merges, on the `ol` VM: confirm `GET /editions/<a known key>`
   answers 200, and time an edition lookup, a page of a large work's editions (`OL52267W`) and an
   author-works page while a `/resolve` is running. The development timings above are from an idle
   machine; the client's retrieval timeout is 10 s. If any of the three is close to it under load,
   stop and raise it before the Rails PR merges.
2. **Rails:** client, controllers, OpenAPI operations, `fetch_page` refusal, prompts, tests and
   the remaining docs.

If the second PR did merge before the first was live, edition lookups and edition pages would
answer 503 until it was. The 404 rule in section 2 keeps them from answering "not found".

After the Rails deploy, one queue run's log should show Open Library tool calls and no
`fetch_page` calls that reached `openlibrary.org`. The nightly `ol-refresh` check is a separate
request to the same site and is not changed here.

## Calls made while writing this up

These were not discussed with Shane; they are the author's, made after a reviewer read the first
draft against the code.

- Edition keys follow redirects, as work and author keys do.
- Author works get a paged service route with a total, a third new route, rather than a tool whose
  paging differs from every other admin list.
- Every record carries its `openlibrary.org` `url`, and agents cite it as the source for what they
  read from our copy.
- The admin lookups have their own circuit breaker.
- The refusal's web-search fallback is in every form of the message, and the cover prompt is
  edited.
- A `ref` is not treated as a secret in logs.

## Left to the builder

- Controller names and how many controllers the four operations share.
- Whether `edition` extends `Books::OpenLibrary::Edition` or adds a value beside it.
- Whether the "unknown record" check lives in the base client or the typed client, so long as it
  stays outside the block the breaker counts.
- Exact wording of tool descriptions, prompt lines and refusal messages, within what sections 3 to
  5 say they must convey.

## Follow-up (next design)

Capacity and search: find what sends about 14,000 `/resolve` calls a day (Goodreads imports are the
first suspect), measure concurrency, threads and memory on the `ol` VM, size the VM for the host
(24 cores, 62 GB now, 128 GB planned), consider sorted copies for edition-keyed lookups, then give
agents a search tool with a slot kept for them.

## As built

- The cost figures in Constraints were measured on narrower queries than the routes run. Whole-route
  figures are in `docs/features/open-library-data-service.md`, "Edition and paged lookups": an editions
  page is three full scans and an author-works page two.
- Rails validates identifier values in two cases the design did not have. A value containing a slash,
  or that is `.` or `..`, is refused with a 422 for every type but `isbn`. For `isbn`, everything that is not a
  letter or digit is removed before the length is checked.
- `language` must be a three-letter code (the data holds MARC codes such as `eng`, `fre`, `ger`) and is
  lowercased before it is sent.
- The `fetch_page` refusal repeats an ISBN from the URL only when it looks like one, and treats other
  spellings of the host (a trailing dot, an encoded dot) as the same host. A URL on another host that
  redirects there is still fetched.
- A 404 and a 503 from the tools each tell the agent what to do next. The 503 says it is no evidence
  about the record.
- `Ref` and `AdminLookup` are the two classes the design left unnamed.
