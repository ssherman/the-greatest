# Public API

Spec: `docs/superpowers/specs/2026-09-12-public-api-framework-design.md`. Code is the source of truth; this page is the map.

MCP: `docs/features/mcp-server.md`. Every operation with an `x-mcp` block is also an MCP tool.

## Shape

- Per-site path, JSON only: `https://<books host>/api/v1/books` (`/developers` prints the real host), `/api/v1/books/{slug}`, `/api/v1/authors`, `/api/v1/authors/{slug}`. The domain comes from the host. Indexes are the site's primary ranking, best first; when there is no primary author ranking yet `/api/v1/authors` is a 200 with empty `data`. Lookup is by slug only, and author show does not embed books; an author's books are `/api/v1/authors/{slug}/books` (below). Music and games resources are later increments. `/api/v1/ranking_configurations` lists the global book rankings (primary first; `kind` is `books` for all of them today), `/api/v1/ranking_configurations/{id}` shows one, and `/api/v1/ranking_configurations/{id}/books` is `/api/v1/books` on that configuration — the same action, resolved from the path, with `rank` relative to it. Only global, unarchived book configurations are addressable; a member's own, an archived one, or the authors configuration is a 404. Configurations are the first resource looked up by integer id (lists have no slug either); a non-numeric id is a routing 404, an unknown one the `not_found` problem. `/api/v1/lists` is the primary configuration's active lists, heaviest first unless `sort=newest` (it also takes `q`; see "Discovery, lists and configuration reads"), and `/api/v1/ranking_configurations/{id}/lists` the same rows on the named configuration — `weight` is always relative to the configuration the row was read through; `/api/v1/lists/{id}` answers for any active list with its weight on the primary or `null`. `/api/v1/lists/{id}/items` is the list's books in the site's order (`position` ascending, unpositioned rows last, then id), restricted to rows that resolve to a book so `total_count` matches the rows and equals the list's `item_count`; `/api/v1/books/{slug}/lists` is the other side, every active list a book is on with its `position`, weighted lists first, ties by list name. Lists have no slug and are addressed by integer id. The list payload carries no editorial flags and no weight breakdown; a list's `source_url` is the original list on the web and is not validated as a URI (a few hold more than one address). Spec: `docs/superpowers/specs/2026-09-20-public-api-lists-and-rankings-design.md`.
- Contract: `web-app/config/api/v1/openapi.yaml`, served at `GET /api/v1/openapi.json` (public, cached an hour). Path items carry `x-domain`, and the served document keeps only the paths routed on the host it was fetched from — the music host's copy does not advertise `/api/v1/books`. Every API integration test validates against it (`assert_api_conform`), and `test/integration/api/v1/contract_coverage_test.rb` fails if a documented response is not exercised.
- Pages: `GET /developers` is the documentation, on every site, edge-cached for a day and rendered from the host's OpenAPI document (so it lists only that host's endpoints; every public `Api::Problem` code has an `#errors-<code>` anchor there, which is what its problem's `type` URI points at; the codes only the mobile app gets are not on the page, and their `type` points at `/api/v1/app/openapi.json`). `GET /developers/tokens` is where a member creates and revokes tokens (`MembershipGate[:api]`, never cached). Create answers with a Turbo Stream that carries the secret exactly once; a revoke refreshes the list and form but never the secret panel. The two write actions answer only in Turbo Streams, by design; there is no JS-off fallback. Links in: the `/members` card (plus a "Connect an AI assistant" button to `/developers#mcp` on a site with MCP tools) and each footer's "API" entry, labelled "API & MCP" where `Mcp::ToolDirectory.public_tools?` is true. There is no header nav item, on purpose. `/developers` is cached for a day and `/api/v1/openapi.json` for an hour, so after a contract change the docs page can trail the served contract by up to about 25 hours.
- Envelope `{"data": …}`; collections add `meta` and `links`. Errors are RFC 9457 `application/problem+json` with a stable `code` (`Api::Problem`).
- **`score`.** Every book row and every author row, wherever one is returned, carries `score` directly after `rank`: the raw ranking score from the same `RankedItem` and configuration as `rank`, as a JSON number (never a string), and null exactly when `rank` is null. `Api::RankAndScore` (`app/lib/api/rank_and_score.rb`) holds the pair and enforces that rule; `BookResource` and `AuthorResource` take it as `params[:rank_and_score]` and, when it is omitted, read the primary ranking themselves (an explicit nil raises).

## Author books and similar books

Plan: `docs/superpowers/plans/2026-11-06-public-api-web-parity-increment-2.md` (increment 2).

- **Author books.** `GET /api/v1/authors/{slug}/books` (`Api::V1::Books::AuthorBooksController`) and `GET /api/v1/ranking_configurations/{id}/authors/{slug}/books` (the same action with `rank` relative to that configuration). Both go through `Books::AuthorBooksQuery`, which the web author page and all-books page also use, so the three cannot disagree. Authored role only (books the author only edited are left out) and catalog books only. Ranked books come first in rank order, then unranked ones (`rank` null) by first publication year, then title. Normal paginated envelope. An unknown or provisional author is a 404; so is an archived, member-owned, authors or unknown configuration.
- **Similar books.** `GET /api/v1/books/{slug}/similar?limit=` (`Api::V1::Books::SimilarBooksController`, over `Services::Books::SimilarBooks`). `limit` is 1 to 25, default 10. It is a top-N, not a paginated list: the body is `{data, meta: {more_available}}` with no `links`. Most similar first, at most two books per author, each with its primary-ranking `rank`. `meta.more_available` is true when more similar books may exist beyond this response (the code is `qualified.size > limit || hits.size >= requested_hit_count`, so at `limit=25` it can be true even though the site would not show more).
- **`raise_on_failure`.** `SimilarBooks.call(book, raise_on_failure: true)` re-raises a failed search instead of answering an empty success. The API passes it so a search outage is a 503 `search_unavailable`, not an empty list; the book page leaves it off and keeps its silent empty card. It is the service's own option and never reaches the similarity query.
- **`.catalog` in `load_books`.** `SimilarBooks` loads only catalog books, so a stale index entry can no longer surface a provisional book. This applies to the book page as well as the API.
- **Author search.** `GET /api/v1/search/authors?q=` (`Api::V1::Books::AuthorSearchesController`). Catalog authors only, best match first, with `rank` from the primary author ranking (null when unranked), at most 100 hits. Book and author search share one `q` parser and the 503 mapping in `Api::SearchBacked` (`app/controllers/concerns/api/search_backed.rb`).
- **MCP.** These are the tools `search_authors`, `list_author_books`, `list_ranking_configuration_author_books` and `list_similar_books`; the order rules in the MCP usage copy name them.

## Discovery, lists and configuration reads

Plan: `docs/superpowers/plans/2026-11-06-public-api-web-parity-increment-3.md` (increment 3). It closes the gap between the website's browse pages and the API: finding the slugs the filters take, searching and ordering lists, and reading a book or a list through a ranking configuration.

- **Category search.** `GET /api/v1/search/categories?q=&type=` (`Api::V1::Books::CategorySearchesController`, over `Books::BrowseQuery.search`, the site's category search). `q` is required, 2 to 100 characters once stripped; missing, blank, too short, too long or sent as an array is a 400. Matches are categories of every type by name or alternative name, ordered first by name-match quality (exact name, name prefix, a word in the name starts with it, name contains it, alternative name only; `Books::BrowseQuery.name_match_quality_sql`). Within each tier `type` (`genre`, `audience`, `location`, `subject`) puts that type's matches first and does not filter the rest out, so with `type=subject&q=war` a genre named exactly "War" still comes before a subject "War crimes"; without `type`, genre comes first within each tier, as on the site, then more ranked books, then name. Only categories with ranked books on the primary ranking come back, and `book_count` counts those ranked books. Subjects and locations with only a handful of ranked books (`browse_min_category_books`, 5 today) are left out, as on `/api/v1/categories`, so a small subject can legitimately return nothing. A query yields at most 60 matches: the controller loads them first and pages that fixed set, so `total_count` never exceeds 60 and paging stops there. The paging links carry `q` and `type`. With no primary ranking the answer is empty.
- **Countries.** `GET /api/v1/countries?sort=` (`Api::V1::Books::CountriesController`). The countries that have ranked books on the primary ranking, with the slug that `country_id` accepts. `sort` is `book_count` (most books first, the default) or `name`; anything else is a 400. A country with no ranked books is left out, and so is "unknown". Each row has exactly `slug`, `name`, `book_count` (ranked books on the primary) and `url`, the site's ranked page for that country. With no primary ranking, `data` is empty.
- **Languages.** `GET /api/v1/languages?sort=` (`Api::V1::Books::LanguagesController`, over `Books::BrowseQuery.languages`). Every language that is the original language of at least one catalogue book (`Books::Book.catalog`), with the slug that `language` and `exclude_language` accept on discover. `sort` is `book_count` (most books first, the default) or `name`; anything else is a 400, and `sort` rides on the paging links. Each row is `slug`, `name` and `book_count` (catalogue books originally in that language). The MCP tool is `list_languages`. Languages have no ISO codes in the data yet, so slugs (`russian`, `ancient-greek`) are the only handle.
- **Lists: `sort` and `q`.** Both apply to `GET /api/v1/lists` and `GET /api/v1/ranking_configurations/{id}/lists`. `sort` is `weight` (the default: heaviest first, a list with no weight yet last, id as the tiebreak) or `newest` (by activation date, newest first); any other value is a 400. `q` matches the list's name, source or URL, case-insensitively, and is at most 200 characters once stripped. A `q` that is sent but empty or only whitespace is a 400 naming `q`, never the unfiltered list; leaving `q` out gives the unfiltered list. Without either parameter the response is what it was before.
- **A book on one configuration.** `GET /api/v1/ranking_configurations/{id}/books/{slug}` is the record `GET /api/v1/books/{slug}` returns, with `rank` taken from the named configuration. A book that configuration does not rank has `rank: null`, not its primary rank. For the primary configuration the two endpoints give the same `rank`.
- **A book's lists on one configuration.** `GET /api/v1/ranking_configurations/{id}/books/{slug}/lists` returns only the active lists the book is on that the named configuration feeds, with that configuration's `weight` and the book's `position`. Heaviest first (ties by list name), a fed list with no weight yet last. Lists that configuration does not feed are absent, and `total_count` matches the rows.
- **A list on one configuration.** `GET /api/v1/ranking_configurations/{id}/lists/{list_id}` is the `/api/v1/lists/{id}` record with `weight` taken from the named configuration. A list that configuration does not feed is a 200 with `weight: null`, as `/api/v1/lists/{id}` is off the primary and as the site's `/rc/:id/list/:id` shows it.
- **Under a configuration the configuration wins.** In every `/ranking_configurations/{id}/…` path, an unknown, archived or member-owned configuration is a 404 before any parameter is checked, so a bad `sort` on a missing configuration is the 404, not a 400.
- **Where `sort`, `q` and `type` go.** They ride on the paging `links` (`self`, `first`, `prev`, `next`, `last`), so following `next` gives the next page of the same ordering. `meta` gets no echo of them, as on `/api/v1/categories` and the search endpoints; `meta.filters` stays the ranked-book filters' key.
- **One text parser, one enum parser.** `text_param!` and `enum_param!` on `Api::V1::BaseController` are the single place a text parameter is bounded (required or optional, minimum and maximum length, array and hash values refused, and a value containing a null byte refused with `<name> must not contain a null byte`, since Postgres and the search clients raise on one) and an enum parameter is checked. Book search, author search, category search and the lists `q` all use them, so each rejects the same inputs the same way with `invalid_parameter` and a `detail` naming the parameter.
- **MCP.** The tools are `search_categories`, `list_countries`, `get_ranking_configuration_book`, `list_ranking_configuration_book_lists` and `get_ranking_configuration_list` (whose `id` is the configuration and `list_id` the list), and `list_lists` and `list_ranking_configuration_lists` take `sort` and `q`. The MCP usage copy names the order rules (category search name matches first, countries most books first, `sort=newest` newest first) and tells the agent to find slugs with `search_categories` and `list_countries` instead of guessing.

## Filters and search

Spec: `docs/superpowers/specs/2026-11-02-public-api-web-parity-design.md` (increment 1). The website's book filters, as API parameters, plus a search endpoint.

- **Where filters apply.** The ranked book collections: `GET /api/v1/books`, `/api/v1/ranking_configurations/{id}/books`, `/api/v1/categories/{slug}/books`, and `/api/v1/ranking_configurations/{id}/categories/{slug}/books` (the category books on a named configuration, `rank` relative to it). Parsing and the limits are the website's (`Books::FilterParams`); `Api::RankedBookFilters` adds the API-only rules and the error mapping.
- **Parameters.** Slugs are comma-separated; repeats and empty entries are dropped.
  - `category_id`: up to 6 slugs, and a book must carry every one. A merged or renamed slug resolves to the live category.
  - `country_id`: up to 10 slugs, and a book from any of them matches. It cannot be sent with `collection`.
  - `year`: books first published that year. It cannot be sent with `published_start` or `published_end`.
  - `published_start`, `published_end`: books first published in or after, or in or before, a year. Years run from -4000 to the current year plus 5.
  - `collection`: one of `women`, `africa`, `asia`, `latin-america`, `western`, `non-western`, the site's curated collections.
- **On category books the path category counts.** It is one more category filter, so `category_id` on `/categories/{slug}/books` intersects with it, and the limit of 6 applies to the union. Passing the path category's own slug adds nothing, but a merged or old slug of it still counts toward the 6 (the results are unaffected).
- **400 versus 404.** Malformed input is a 400 `invalid_parameter` whose `detail` names the parameter: a blank value (`category_id=`) or one made only of separators (`country_id=,`), an array or hash value (`category_id[]=x`), too many slugs, a non-integer or out-of-range year, an unknown `collection`, and the forbidden combinations above. A blank value is an error, not "unfiltered". A well-formed slug that names nothing is a 404 `not_found` whose `detail` names the parameter and the slug (`No category_id matches "x"`). A missing path resource (ranking configuration, then path category) is answered before any filter, and a bad filter before a bad page.
- **`meta.filters`.** Echoes only the filters that were sent, in canonical form: slugs sorted with merged ones replaced by the live slug, years as integers, `collection` as its slug. On category books the path category is left out of `category_id`. An unfiltered request has no `meta.filters` key, so existing responses are unchanged. `links.first/prev/next/last` carry the same filters, so following `next` gives the next page of the same filtered list.
- **Search.** `GET /api/v1/search/books?q=` (`Api::V1::Books::BookSearchesController`; same OpenSearch query as the site's search, `Books::BookSearchQuery.hit_ids`). Catalog books only (standalone, not provisional), best match first, in the normal collection envelope with `rank` from the primary ranking (null when unranked). A query yields at most 100 hits, so `total_count` is at most 100 and paging stops there; the count and pages come from the books that exist in Postgres, so a stale index id never makes a page shorter than its meta promises. `q` is required and at most 200 characters (after stripping): missing, blank, over the limit, or sent as an array is a 400. Paging links carry `q`. Search takes no filter parameters. Authors have their own search, `GET /api/v1/search/authors?q=` (see "Author books and similar books").
- **503 `search_unavailable`.** OpenSearch being unreachable, timing out, or answering 5xx/429 (`Search::Shared::Client::UNAVAILABLE_ERRORS`) is a documented 503, not a generic 500; a 4xx from the cluster is not in that list and surfaces as a 500; the client should retry shortly. It has an `#errors-search_unavailable` anchor on `/developers` like every other public problem code.

## Discover books

Spec: `docs/superpowers/specs/2026-11-15-discover-books-design.md`. `GET /api/v1/discover/books` (`Api::V1::Books::DiscoverBooksController`, operation `discoverBooks`, MCP tool `discover_books`, scope `books:read`) runs the saved-search engine (`Books::SavedSearchQuery` over `Search::Books::Search::BookAdvanced`, see `docs/features/saved_searches.md`) as a read API. Unlike `list_books` it can return unranked books and filter by language, length and exclusions. It saves nothing. The path mirrors `/api/v1/search/books`, because `/api/v1/books/discover` would shadow a book whose slug is `discover`. `Api::DiscoverBookFilters` translates the parameters into the engine's criteria hash.

- **Parameters.** All optional; with none, the whole catalogue in rank order. Slugs are comma-separated.
  - `category_id`, `exclude_category_id`: up to 6 slugs each. Merged and renamed slugs resolve as in `list_books`.
  - `category_match`: `all` (the default, a book must carry every category) or `any`. Only valid with `category_id`. The saved-search form defaults to `any`; the API deliberately matches `list_books`.
  - `country_id`, `exclude_country_id`: up to 10 slugs each.
  - `language`, `exclude_language`: up to 10 language slugs each, matched against the book's original language.
  - `length`: any of `very_short, short, medium, moderate, long, very_long`. A book with no length never matches.
  - `year`, or `published_start` / `published_end`: first published, inclusive, same bounds as `list_books`. `year` cannot be combined with the range.
  - `ranked`: `all` (default), `ranked` or `unranked`. `rank_min`, `rank_max`: positive integers up to 2147483647 (the index stores `ranked_position` as an int32) on the primary ranking, inclusive; either implies ranked only.
  - `order`: `rank` (default) or `random`. `seed`: a positive integer up to 2147483647, only with `order=random`.
  - `hide_read`: `true` or `false` (default). `true` leaves out the books on the token's user's read list.
  - `page`, `per_page`: the standard paging parameters.
- **400s** (`invalid_parameter`, `detail` names the parameter): a blank, array or hash value; too many slugs; an unknown `length`, `ranked`, `order` or `category_match`; `category_match` without `category_id`; `year` with a range; `rank_min` above `rank_max`; a rank bound with `ranked=unranked`; `seed` without `order=random` or not a positive integer; a `hide_read` that is not `true` or `false`; a slug both included and excluded.
- **404.** A category, country or language slug that names nothing is a 404 `not_found` naming the parameter and slug. It is never treated as "unfiltered".
- **Random order.** The query is wrapped in a seeded `function_score`. With no `seed` the server picks one. It comes back as `meta.seed` and rides on every `links` URL, so following `next` continues the same shuffle. A book reindexed between two pages can move in the shuffle; that is accepted.
- **The 10,000-result window.** OpenSearch serves at most 10,000 results deep. `meta.total_count` stays exact (the query sets `track_total_hits`, so it never shows a lower bound), but `meta.total_pages`, `links.next` and `links.last` stop at the last reachable page, `ceil(10000 / per_page)` (`Api::Page`'s `max_page:`). That page can be short when `per_page` does not divide 10,000. Any page after it is a 400 telling the client to narrow the filters.
- **Response.** The `Book` collection shape; `rank` is the primary rank, null when unranked. `meta.filters` echoes the filters sent, in canonical form (sorted slugs), and `meta.order` is always present. With no primary ranking calculated, `data` is empty. OpenSearch being down is the documented 503 `search_unavailable`.
- **Limits.** Ranks and rank filters are the default primary ranking's only. Provisional books are never returned. `list_countries` lists only countries with ranked books, though discover accepts the slug of any country.

## Authentication

`Authorization: Bearer tg_…`. Tokens are `ApiToken` rows storing only a SHA-256 digest; the secret is shown once (`Services::Api::Tokens.generate`, which with `authenticate` and `record_use` owns the token lifecycle; the model holds only validations). `Services::Api::Authenticator` is the only code that decides who is calling; it yields an `Api::Principal` (user, token, scopes, tier, and an install id for a signed-out install of the mobile app, which has no user). With a personal token, a person needs an active membership (`User#member?`), unless the token holds an admin scope they may still use (see "Admin permissions"); a service account (`User#account_kind == service`) does not and gets the `system` tier.

Failures follow RFC 6750: 401 `WWW-Authenticate: Bearer` / `Bearer error="invalid_token"`; 403 `membership_required` (no challenge); 403 `Bearer error="insufficient_scope", scope="…"`.

Members mint tokens at `/developers/tokens`: a name (≤60 chars), any scope they are eligible for (the three reads, the two library scopes and `books:rankings:write`; admin scopes only for admins), and an expiry of never, 30, 90 or 365 days. Ten per account.

A second kind of bearer token comes from the MCP server's OAuth sign-in (`docs/features/mcp-server.md`, "Signing in with OAuth"). It works only on `/api/mcp`: `Services::Api::Authenticator` ties it to that path, so on `/api/v1/*` it is a 401 `invalid_token`, with the same body and headers as any other bad token. Personal tokens are the only credential the REST API takes from anyone but our own mobile app, which has two of its own (see "App access").

## Scopes

`Api::Scopes` — `books:read`, `music:read`, `games:read`, `books:library:read`, `books:library:write` (see "Library (my lists)"), `books:rankings:write` (see "My rankings"), plus the admin scopes under "Admin permissions". Members may mint the three reads, the two library scopes and `books:rankings:write`; service accounts get the read and library scopes only (never an admin scope, even if the account holds an admin role). `Api::V1::<Domain>::BaseController` declares `require_scope`. Hierarchy is live: `books:library:write` implies `books:library:read`. A scope marked `writes` is never pre-ticked on the token form (nor are admin scopes).

## Library (my lists)

Spec: `docs/superpowers/specs/2026-11-16-library-api-design.md`. A member reads and edits their own book lists. Controllers are `Api::V1::Books::My::{Lists,ListBooks,BookLists}Controller`; all paths are in the public `openapi.yaml`.

- **Scopes.** `books:library:read` reads; `books:library:write` writes and implies read. On a personal token or an OAuth connection both need membership (or a service account), like `books:read`; the mobile app's readers hold them without one (see "App access"). Admin scopes do not imply them. Personal tokens get them from the token page; OAuth offers them on `/api/mcp` (connecting still needs `books:read`).
- **Addressing.** `{list}` is a list id or one of `favorites`, `read`, `reading`, `want_to_read`. Another member's list is a 404. Books are addressed by catalogue slug; a provisional book is unknown.
- **Endpoints.**
  - `GET /api/v1/my/lists`: default lists first, then custom ones. Creates missing default lists.
  - `GET /api/v1/my/lists/{list}/books`: paged. `sort` is `position` (default), `added` or `completed_on` (`read` list only).
  - `GET /api/v1/my/books/{slug}/lists`: which of my lists hold the book.
  - `POST /api/v1/my/lists`: `name`, optional `description`, `public`, `books`. Always a custom list.
  - `PATCH /api/v1/my/lists/{list}`: `name`, `description`, `public`. A default list's name is fixed (422).
  - `DELETE /api/v1/my/lists/{list}`: custom lists only (422 on a default list). Removes the list's items in one statement. It does no reading-goal purge, because goals count only the `read` list.
  - `POST /api/v1/my/lists/{list}/books`: `books` (1 to 50 slugs), optional `completed_on` (`read` list only, not in the future).
  - `PATCH /api/v1/my/lists/{list}/books/{slug}`: `completed_on` and/or `position`. Position is the stored one, 1 to the item count including hidden provisional books, so visible positions can skip numbers. Setting it marks the list `manually_ordered`.
  - `DELETE /api/v1/my/lists/{list}/books?books=…`: removes books. A book not on the list is a `not_present` no-op.
- **Shapes.** The List shape has no `api_url`; `books_api_url` is the link to its books. Write results are one `{book, outcome}` per slug in request order (`added`, `moved`, `already_present`, `updated`, `removed`, `not_present`), plus `meta.list` and `meta.library_changes_remaining`.
- **Rules.** Adding to `read` takes the book off `reading` and dates it today if it had no date. Batches are all or nothing: one unknown slug is a 404 naming every unknown slug, and any failure rolls the call back. Duplicate slugs in one request are collapsed.
- **Budget.** `config.x.api.library_changes_per_day` (1,000), per user per UTC day, shared by all tokens. Each book a call names counts once, including books sent with list creation. List create, edit and delete, reads, the web UI and Goodreads imports cost nothing. The call reserves its whole count first; if that exceeds the budget it is a 429 `rate_limited` with `Retry-After` set to the next UTC midnight, and nothing changes. A call that fails otherwise releases its reserve.
- **Caps.** Batch size `config.x.api.library_batch_max` (50). Custom lists per member `config.x.api.max_custom_lists` (500), API creation only. `name` is 1 to 100 characters, `description` up to 1,000.
- **Errors.** 400 for a malformed body, a wrong type, a bad date or a batch outside 1 to 50. 404 for an unknown list or book. 422 (`unprocessable`, a code added with this feature) for a rule the request breaks. `invalid_parameter` now covers request bodies as well as query parameters.
- **Known gaps.** The browser's cached list state (`/user_list_state`) can lag API writes by up to an hour; `/my/lists` is immediate. Provisional (not yet catalogued) books are left out of reads and `book_count`. Until the books cutover, the weekly legacy sync puts legacy-origin lists back to match legacy, which reverts API writes on them. The cutover is expected within days.

## My rankings

Spec: `docs/superpowers/specs/2026-11-29-members-only-rankings-and-api-design.md`. A member creates and manages their own book rankings (`docs/features/user-ranking-configurations.md`). Scope `books:rankings:write` implies `books:read`, is never pre-ticked, and the policy still requires an active membership (403 `membership_required`). Controllers are under `Api::V1::Books::My::`; paths are in `openapi.yaml`.

| Operation | Method and path | Scope |
| --- | --- | --- |
| `listMyRankingConfigurations` | `GET /api/v1/my/ranking_configurations` | `books:read` |
| `getMyRankingConfiguration` | `GET /api/v1/my/ranking_configurations/{id}` | `books:read` |
| `createMyRankingConfiguration` | `POST /api/v1/my/ranking_configurations` | `books:rankings:write` |
| `updateMyRankingConfiguration` | `PATCH /api/v1/my/ranking_configurations/{id}` | `books:rankings:write` |
| `deleteMyRankingConfiguration` | `DELETE /api/v1/my/ranking_configurations/{id}` | `books:rankings:write` |
| `addMyRankingConfigurationLists` | `POST /api/v1/my/ranking_configurations/{id}/lists` | `books:rankings:write` |
| `removeMyRankingConfigurationLists` | `DELETE /api/v1/my/ranking_configurations/{id}/lists?list_ids=1,2` | `books:rankings:write` |
| `listMyRankingConfigurationAvailableLists` | `GET /api/v1/my/ranking_configurations/{id}/available_lists` | `books:read` |
| `refreshMyRankingConfiguration` | `POST /api/v1/my/ranking_configurations/{id}/refresh` | `books:rankings:write` |

- **Changes on top of a starting point.** `settings` and `penalties` on create and update are changes, never a complete set. Create starts from the official ranking (default) or `scratch`; a penalty not named keeps its starting value.
- **Penalty ids and tags.** `GET /api/v1/penalties` returns each penalty's `id`; `penalties` is keyed by it. Every list row carries `penalty_tags`, the ids of penalties attached to that list. To leave out a kind of list, find its penalty id, page `/api/v1/lists`, and pass the matching list ids as `exclude_list_ids` on create (official start), or `list_ids` to pick lists on a scratch start.
- **Which ranking ids are addressable.** The nested reads (`/api/v1/ranking_configurations/{id}/books`, `/lists`, and the rest) accept a published ranking, the caller's own, or one shared by its owner. Anyone else's private ranking is a 404, never a 403. `/my/ranking_configurations` lists only the caller's own.
- **Recalculation.** Create starts a run that does not count. Update, add-lists and remove-lists only set `needs_refresh`; `refresh` starts a run and answers 202. Poll `get` until `refresh_status` is `idle` or `failed`. A run is a few minutes.
- **Cap.** 20 refreshes per user per rolling 24 hours, one counter shared with the web Refresh button (`RankingConfigurations::RefreshCap`); `refreshes_remaining` on `get` says what is left. A run already in flight is a 409 and costs nothing; spent allowance is a 429 with `Retry-After`; a refused start that is not a 409 in-flight (a 503 when the run could not be queued) still counts.
- **Limits.** 5 rankings per member (422 past that); 1,000 list ids per call. Every response is `no-store`.

## Admin permissions

Spec: `docs/superpowers/specs/2026-11-01-api-admin-permissions-design.md`. A token may now carry admin scopes, and an admin needs no membership.

- **Three checks, every request.** (1) The token's granted scopes are expanded through `implies:` and intersected with what the owner is eligible for right now (`Api::Scopes.effective`); (2) the endpoint's `require_scope` must be satisfied by that set; (3) the Books policy behind the action (`destroy?` on the source and the target for a merge) must allow the user. A demoted owner's token shrinks on the next request; nothing is cached on the token.
- **Eligibility** lives on each scope in `Api::Scopes::ALL` (`eligible`, `->(user, member)`):

  | Scope | Who may hold it |
  |---|---|
  | `books:read`, `music:read`, `games:read` | an active member, or a service account |
  | `books:admin:read` | `Books::BookPolicy#index?`; implies `books:read` |
  | `books:admin:write` | `Books::BookPolicy#update?`; implies `books:admin:read` |
  | `books:admin:merge` | `Books::BookPolicy#destroy?`; implies `books:admin:write` (so it implies read too) |

  `eligible_for(user)` is the passing scopes plus everything they imply; `mintable_by(user)` is the same set. `/developers/tokens` is open to anyone who can mint at least one scope, and never pre-ticks an admin scope.
- **Must expire.** `ApiToken` rejects a token with any admin scope and no `expires_at`.
- **Authenticator.** Scopes on the `Api::Principal` are the effective ones. A person with no effective scope and no active membership gets 403 `membership_required`. A person whose token holds any admin scope gets the `admin` rate-limit tier (`config/initializers/api.rb`, 600/min and 200,000/day); service accounts stay on `system` (and cannot hold admin scopes). The tier selects only the limits: counters are keyed on the account, as for every tier.
- **Endpoints** (`Api::V1::Admin::Books::*`, business logic in `Services::Books::AdminMerge`; bearer auth, same envelope and problem format):
  - `GET /api/v1/admin/books?q=` and `GET /api/v1/admin/authors?q=` need `books:admin:read`. `q` is required; pagination links carry it.
  - `POST /api/v1/admin/books/{id}/merge` and `POST /api/v1/admin/authors/{id}/merge` need `books:admin:merge`. `{id}` is the target. Body `{"source_id": …, "dry_run": false}`; `source_id` is a JSON integer or a string of plain decimal digits, at least 1 (`"010"` is 10, not octal; 0 and negatives are 400 `invalid_parameter`). A dry run validates and reports without changing anything, but it runs after authorization, so it enforces the same scope and policy checks. A real merge writes one `event=api_admin_merge` log line (token, user, record type, source, target). The 200 carries `warnings` for follow-up work that could not complete after the commit; a refusal says which record was refused.
- **Book submission endpoints** (`Api::V1::Admin::Books::BookSubmissionsController`; business logic in `Services::Books::BookSubmissions`, see `docs/features/user-added-books.md`): `GET /api/v1/admin/book_submissions` and `GET /api/v1/admin/book_submissions/{id}` need `books:admin:read`. `POST .../claims`, `POST .../{id}/details` and `POST .../{id}/skip` need `books:admin:write`. `POST .../{id}/approve`, `.../merge` and `.../reject` need `books:admin:merge`; merge and reject take `dry_run`, which is false when absent, so a call without it runs for real (it must be `true` or `false`; the admin page, by contrast, previews unless it gets an explicit "false"). A claim leases rows for 30 minutes under one `lease_token`, and every write sends it: a lost lease or a row already decided is a 409, a refused call a 422. These are eight operations, taking the admin document to 84 tool operations (it has 85 `operationId`s; `getAdminOpenapi` is not a tool). The matching MCP tools are in `docs/features/mcp-server.md`, "Book submission tools". The admin page has a Copy prompt for the queue.
- **Category endpoints** (`Api::V1::Admin::Books::CategoriesController`, `BookCategoriesController`, `AuthorCategoriesController`; spec `docs/superpowers/specs/2026-11-02-categories-api-design.md`). Ids are numeric and parsed strictly, as for merge. Every write also passes `Books::CategoryPolicy` (and `Books::BookPolicy`/`AuthorPolicy#update?` for tagging).
  - `GET /api/v1/admin/categories?q=&type=&status=` and `GET /api/v1/admin/categories/{id}` need `books:admin:read`. `status` is `active` (default), `deleted` (deleted without a merge), `merged` or `all`; `type` is `genre`, `location`, `subject`, `theme` or `audience`; `q` is optional (without it the list is by name) and matches name or alias. Detail answers for a category in any status.
  - `POST /api/v1/admin/categories` and `PATCH /api/v1/admin/categories/{id}` need `books:admin:write`. Body keys `name`, `description`, `category_type`, `alternative_names`, `parent_id` (null clears it); names are stripped, unknown keys ignored. Both go through `Categories::Editor`, the same service as the admin UI. A name that another active category of the same type already uses, as a name or an alias, is a 422 (`Categories::NameGuard`); a case-only rename of the category itself is not. A deleted or merged category cannot be edited (422). Moving a location or retyping into or out of location queues the ancestor reconcile in the background.
  - `POST /api/v1/admin/books/{id}/categories` and `POST /api/v1/admin/authors/{id}/categories` (body `{"category_id": …}`) tag; `DELETE …/categories/{category_id}` untags. Both need `books:admin:write` and run through `Categories::ItemLinker`, shared with the admin UI. Tagging a category the item already has is a 200 no-op. A deleted or merged category, or one from another site, is a 422. Untagging a category the item lacks is a 404; untagging an inherited ancestor location is a 422 naming the more specific location to remove instead. The 200 body lists the item's categories with their `source`.
  - `POST /api/v1/admin/categories/{id}/merge` needs `books:admin:merge`. `{id}` is the target; body `{"source_ids": [1 to 50 distinct ids, not the target], "dry_run": false}`. `dry_run` must be `true` or `false` (a JSON boolean or the string), anything else is a 400. Nothing merges until every record exists, the policy allows each one and `Categories::Merger.refusal` accepts each pair (422 naming the refused sources); a dry run reports each source's book and author link counts. Merges then run one at a time, each in its own transaction. If one fails, the 422 lists `merged`, `failed` and `not_attempted`. If only the work after commit fails (reindex queueing, ancestor reconcile) the source counts as merged and appears under `post_commit_errors`.
  - `DELETE /api/v1/admin/categories/{id}` needs `books:admin:merge` and soft deletes. **Warning:** it removes every book and author link to the category, and restoring the category does not bring the links back. Child places of a deleted location keep pointing at it. `?dry_run=true` returns the link counts it would remove (`book_links_removed`, `author_links_removed`) without changing anything; the four protected categories (Fiction, Nonfiction, Poetry, Religion & Spirituality) and an already deleted category are 422. Prefer a merge when the links should survive.
  - Each successful write logs one `event=api_admin_category_*` line (`create`, `update`, `merge`, `delete`, and `api_admin_category_link` for tagging) with the token and user; update lists the changed attribute names, never values. Refused writes log nothing, except a failed merge, which logs `outcome=failed`.
- **Public category endpoints** (any `books:read` token, in the public `openapi.yaml`): `GET /api/v1/categories?type=&sort=` lists categories with ranked books on the primary ranking (`type` is `genre` (default), `location`, `subject` or `audience`; the site's word "settings" is a 400; `sort` is `book_count` or `name`), `GET /api/v1/categories/{slug}` shows one, and `GET /api/v1/categories/{slug}/books` is the primary ranking filtered to it, best first, in the `/api/v1/books` shape (and takes the filters under "Filters and search"). Show accepts any active books category, and an old or merged slug resolves to the live category; a slug naming a category that was deleted without a merge is a 404. `parent` is the live parent, or null. `book_count` counts ranked books, not all links.
- **Contract.** `web-app/config/api/v1/admin_openapi.yaml`, served at `GET /api/v1/admin/openapi.json`. Admin paths are not in the public `openapi.yaml`, so `/developers` and `/api/v1/openapi.json` never advertise them.

## Rate limits

`config/initializers/api.rb`. Keyed on the account (the mobile app counts apart, see "App access"), two fixed windows (calendar minute, UTC day), counted by `Services::Api::RateLimiter` on `config.x.rate_limit_store`. Headers on every authenticated response: `X-RateLimit-Limit/Remaining/Reset` and `X-RateLimit-Daily-Limit/Remaining/Reset`; 429 adds `Retry-After`. Unauthenticated failures count per visitor IP (minute window only). An address inside a configured connector egress range counts against a shared per-range budget instead (`config.x.api.connector_egress_ranges`; see `docs/features/mcp-server.md`).

## App access

Spec: `docs/superpowers/specs/2026-12-29-mobile-app-api-access-design.md`. The books mobile app calls this API for readers who have no membership, and for people who are not signed in. Nothing here changes for personal tokens or MCP connections.

**It is on for the apps listed in configuration.** `app_check_apps` and `app_check_project_number` in `config/initializers/api.rb` name the Firebase project and the apps whose App Check tokens are accepted; the iOS app (bundle id `org.thegreatestbooks.www`) has been listed since 2026-12-31. With either one blank every App Check token is refused (outside development, see below), so no guest pass or app token can be issued or used.

- **Two credentials.** The app sends both on every request. `X-Firebase-AppCheck` carries a Firebase App Check token, Google's signed statement that the request comes from our app; it names the app, not the person or the phone. `Authorization: Bearer` carries a guest pass (`tgg_…`) when nobody is signed in, or an app token (`tga_…`) when somebody is. Neither works without the other. `Services::Api::Authenticator` checks App Check first, because it needs no database read. This is what it answers on the endpoints that accept the app's credentials, which is all of `/api/v1` except the admin API, the two OpenAPI documents and the app's credential endpoints (see "Endpoints" below):

  | The request carries | Result |
  |---|---|
  | A personal token (`tg_…`), with or without an App Check header | What it always was. App Check is not looked at |
  | A valid App Check token and a live guest pass | A guest: that install of the app, no user |
  | A valid App Check token and a live app token | A reader: that user |
  | A valid App Check token and no `Authorization` | 401 `unauthenticated` |
  | A valid App Check token and any other bearer | 401 `invalid_token` |
  | A guest pass or an app token, and no App Check token | 401 `app_check_failed` |
  | An App Check token that fails verification, and no personal token | 401 `app_check_failed` |
  | An App Check token while Google's keys are unavailable, and no personal token | 503 `service_unavailable` |

- **Where it works.** `/api/v1` only, and never `/api/v1/admin`. On the admin API, `/api/mcp` and `/api/mcp/admin` a guest pass or an app token is a 401 like any unknown bearer. MCP asks only for `books:read`, so without this rule a free account would get a paid benefit.
- **What a guest may do.** `books:read` and nothing else. A guest has no user (`Api::Principal#user` is nil), sees global rankings and members' shared ones, and gets 401 `sign_in_required` from anything that needs a person: the library, `/my/ranking_configurations`, `hide_read=true` on discover, any write.
- **What a reader may do.** `books:read`, `books:library:read` and `books:library:write`, whatever the account's membership or role. An admin's phone holds no admin scope. These are fixed lists on `Api::Principal` and do not go through `Api::Scopes.effective`. A scope outside them is the usual 403 `insufficient_scope`.
- **App Check verification** (`Services::Api::AppCheck`). RS256 signature, `typ`, expiry, issuer, audience, and an app id listed in `app_check_apps`. Google's public keys are cached in the process. They are refetched once they are five hours old, and if that fails the held ones are used until they are six hours old. While a fetch is in flight, other app requests in that process wait for it, up to its 5-second timeout. No key fetch, whether for an unknown key id or for an ageing set, starts within 30 seconds of the last one; once the last one has finished, a request in that time is answered from the keys already held, so a Google outage does not tie up the web server. Verification never fails open: with no keys younger than six hours the app gets the 503 until a fetch succeeds. A refused token logs `event=api_app_check_refused` with the reason and never the token.
- **Guest passes** (`Services::Api::GuestPasses`). A pass holds a random install id and its expiry, 90 days after issue, inside a payload Rails signs. Nothing is stored. The signing key is derived from a purpose string of its own, so nothing else the app signs passes for one. One pass cannot be revoked; changing the purpose string revokes all of them, and each install then asks for a new one.
- **App tokens** (`Services::Api::AppSessions`). A row in `sessions`, the table browser sessions use, holding the token's SHA-256 digest. See "Sessions" in `docs/features/authentication.md`.
- **Two tiers, on their own counters.** `app` counts a reader per account (300 a minute, 30,000 a day), apart from that account's tokens and connections, so using the phone never spends a member's API allowance. `app_guest` counts a guest per install (300 a minute, 20,000 a day). It is not per address because a mobile network puts thousands of phones behind one, and strangers must not use up each other's allowance. The library's `library_changes_per_day` is still one budget per account, whatever the client.
- **Per-address windows.** These stop floods and are not the working limit. Each is per minute and always counts the single address (the /64 for IPv6), never a connector range:

  | Config key | Counts | Limit |
  |---|---|---|
  | `app_guest_address_per_minute` | guest requests while the install is within its own allowance, verified app requests whose bearer was missing or refused, and sign-outs that found no session | 6,000 |
  | `app_guest_pass_per_minute` | new guest passes | 600 |
  | `app_session_per_minute` | sign-ins | 30 |
  | `app_sign_in_hint_per_minute` | sign-in hints | 20 |

  A guest's own windows are counted first. Once they refuse it, its requests stop counting on the address, so one looping install cannot use up its neighbours' ceiling. A 429 from the address window carries that window's headers and no daily ones.

- **nginx is the real shared limit.** `deployment/nginx/nginx.conf` allows each address 90 requests a second with a burst of 200, and 200 concurrent requests, across all traffic, the website included. That is about 5,600 requests in a minute, so a single IPv4 address reaches nginx's limit before the 6,000 guest ceiling. Only an IPv6 /64 can reach the ceiling, because nginx counts full addresses. An nginx 429 has no `Retry-After` and no problem body. The app must back off on any 429, with or without `Retry-After` or JSON.
- **The failure window.** A request whose App Check token verified is neither refused by the per-IP failure window nor counted on it, so one bad phone cannot lock out its neighbours. A request App Check refused counts on it like any other failed authentication, on the credential endpoints too, and is a 429 once the window is over. A verified sign-out that finds no session counts on the guest address window instead. A bearer shaped like a personal token keeps the refusal before any lookup on an address over that window, even with an App Check header beside it. The 503 for missing keys counts on no window: it is our outage, not the caller's.
- **Errors.** The app-only codes are `Api::Problem::APP_DEFINITIONS`. Their `type` points at `/api/v1/app/openapi.json`, and `/developers` does not list them. `app_check_failed` and `sign_in_required` carry no `WWW-Authenticate`; the app switches on `code`.
- **Endpoints** (`Api::V1::App::*`, books host only). The first four are the credential endpoints: they need a valid App Check token whatever else is sent, never ask for a live bearer, and send no rate-limit headers except on a 429. `me` goes through the authenticator and the tiers above.
  - `POST /api/v1/app/guest` answers 201 with a guest pass and its `expires_at`.
  - `POST /api/v1/app/session` takes `firebase_id_token` and answers 201 with an app token, its `expires_at` and the user. It runs `Services::AuthenticationService`, as the site's sign-in does, so accounts are found, linked and created by the same rules. Each way it can fail has its own problem code.
  - `DELETE /api/v1/app/session` ends the session of the bearer it is sent. It is a 204 for a dead, unknown or missing bearer too, or a 429 when the address is over its guest window.
  - `POST /api/v1/app/sign_in_hint` takes `email` and answers with the social provider that address signs in with, or `data: null`. Null covers a password account and no account alike. The rule is `Services::AuthProviderHint`, shared with the site's `check_provider`.
  - `GET /api/v1/app/me` is the signed-in reader: `id`, `name`, `email`, `provider`. A guest gets `sign_in_required`. A personal token that can read books gets 403 `forbidden`, with or without an App Check header, because `books:read` does not cover the account's email address.
- **Contract.** `web-app/config/api/v1/app_openapi.yaml`, served at `GET /api/v1/app/openapi.json` (public, cached an hour). The public `openapi.yaml` is unchanged: `/developers` and the MCP tools are built from it and must not offer what a member's token cannot call. So it does not say that its books operations also accept the app's credentials, or list the errors only the app can get there (`app_check_failed`, `sign_in_required`, and the 503 on most operations). A client generated from it with closed enums cannot decode those; the app document's description says how the app must handle them. `test/integration/api/v1/app_contract_coverage_test.rb` fails if a response in the app document is not exercised.
- **Development.** `app_check_enforced` is false there and true everywhere else. With it off, any non-blank `X-Firebase-AppCheck` value is accepted, with no app configured, so the endpoints can be called with curl. The bearer is still checked.

## Service accounts

```
bin/rails api:service_account:create NAME=agent-runner SCOPES=books:read,music:read,games:read
bin/rails api:service_account:token  NAME=agent-runner TOKEN_NAME=prod-2 SCOPES=books:read
bin/rails api:token:revoke ID=42
```

Each prints only the secret. `Services::UserAuthenticationService` scopes every lookup to `User.person`, so a service account can never sign in or be linked.

## Testing the pages

`test/controllers/developers_controller_test.rb` compares `/developers` signed out and signed in
(it is edge-cached, so any per-visitor byte would leak) and pins an anchor per public problem code.
`test/controllers/developers/tokens_controller_test.rb` covers the gate, the cap, the once-only
secret and the Turbo Stream shapes. Playwright: `e2e/tests/books/developers.spec.ts` (anonymous),
`books/account/developers.spec.ts` (signed-in non-member), `books/member/developers-tokens.spec.ts`
(the member account, see `docs/features/e2e-testing.md`).

## Edge

API paths sit under `/api/` because the edge treats that prefix as the API. The edge rules live in the
private `the-greatest-cloudflare` repo, which is the source of truth; this public repo records none of
their details. What gates `/api/` inside the app:

- Auth on every endpoint except the two OpenAPI documents below and the app's credential endpoints, then
  the rate limit for the caller's tier (see "Rate limits"). The credential endpoints need a valid App
  Check token instead (see "App access").
- `Services::Api::RateLimiter`'s per-IP window for unauthenticated failures, and that same per-IP window
  on `/api/v1/openapi.json` and `/api/v1/app/openapi.json`, the only `/api/v1` routes that need no
  credential.

Caching: API responses are `private, no-store`. Those two documents send `public, max-age=3600` and no
rate-limit headers, so a cached copy cannot mislead.

## Not yet

music/games resources. The MCP server is shipped, with OAuth sign-in on `/api/mcp`; see
`docs/features/mcp-server.md`.
