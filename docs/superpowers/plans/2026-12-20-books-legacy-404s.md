# Books Legacy 404s Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Redirect the old books site's addresses that now 404 (the `/v/<view>` prefix, root icons, merged-record legacy ids, `ranking_details`, `all_books`), let link-preview fetchers past the browser check, and give book pages a canonical link.

**Architecture:** Route-level 301s on the books host for the prefix and the icons, with the prefix logic in one pure function (`Books::LegacyViewPath`). The two legacy controllers share a concern that follows `record_redirects` when an id is gone. `allow_browser` gets an `unless:` predicate.

**Tech Stack:** Rails 8 routes, Minitest integration tests, `RecordRedirect` model.

**Spec:** `docs/superpowers/specs/2026-12-20-books-legacy-404s-design.md`

## Global Constraints

- Work in `/home/shane/dev/the-greatest/.claude/worktrees/books-legacy-404s/web-app`. Prefix Rails commands with `mise exec --`. First run once: `mise exec -- bin/rails db:test:prepare`.
- Books-host tests: `host! "dev-new.thegreatestbooks.org"`. Other hosts: `Rails.application.config.domains[:music].to_s.split(",").first` (see `test/controllers/errors_controller_test.rb`).
- Redirect tests assert status and `Location` only, never HTML. The canonical test asserts the `link[rel=canonical]` href only (same style as `og:image` tests in `test/controllers/books/books_controller_test.rb`).
- All redirects are 301. View types are exactly `grid|table`.
- `ArgumentError` warning: segment constraints must not use `\A`/`\z` anchors.
- Lint is `bundle exec standardrb` (not rubocop). Do not run brakeman. No push, no PR.
- Every commit message ends with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. A `/v/` path containing characters `URI.parse` rejects (raw `|`, `"`, `{`) must not 500: Rails' `Redirect#serve` calls `URI.parse` on the target. Expect a 301 with the character percent-encoded. Test in Task 1.
2. Already-encoded paths (`/v/table/the-greatest/french%252Cbulgarian/books`) must keep their encoding byte for byte, not decode or double-encode. Test in Task 1.
3. A merge chain (A merged into B, then B into C) must land on C, and a cycle in `record_redirects` must 404, not loop. Tests in Task 3.
4. The `/v/lists` and `/v/searches` redirects must still win over the catch-all. Existing tests in `test/controllers/books/lists_controller_test.rb:218-224` and `test/controllers/saved_searches_controller_test.rb:354-366` guard this; run them in Task 1.
5. The browser check must still block an ordinary old Safari with no preview token (the exemption must not open the gate). Test in Task 4.

---

### Task 1: `/v/<view>` prefix redirects

**Files:**
- Create: `app/lib/books/legacy_view_path.rb`
- Create: `test/lib/books/legacy_view_path_test.rb`
- Modify: `config/routes.rb` (end of the books block, the two `v/:view_type/:collection...` routes at about lines 1515-1518)
- Test: `test/controllers/books/collections_controller_test.rb` (add integration tests next to "a legacy view-type url redirects to the bare slug")

**Interfaces:**
- Produces: `Books::LegacyViewPath.target(path:, query_string:) -> String`. `path` is `request.path` (raw, still percent-encoded) beginning `/v/grid` or `/v/table`. It returns a site-relative path, with `?query` appended when `query_string` is present, that `URI.parse` accepts.

- [ ] **Step 1: Write the failing unit tests** in `test/lib/books/legacy_view_path_test.rb` (`module Books; class LegacyViewPathTest < ActiveSupport::TestCase`), each one `assert_equal expected, Books::LegacyViewPath.target(path:, query_string:)`:

| test name | path | query_string | expected |
|---|---|---|---|
| strips the prefix from a filter path | `/v/table/the-greatest/repatriation,memoir/books` | `""` | `/the-greatest/repatriation,memoir/books` |
| keeps the rest of a long filter path | `/v/table/the-greatest/horror/books/written-by/persian,belgian,scottish/authors/from/-10000/to/1935` | `""` | same without `/v/table` |
| strips grid too | `/v/grid/the-greatest/fiction/books/written-by/scottish,argentinian/authors/since/1973` | `""` | without `/v/grid` |
| keeps the query string | `/v/grid/the-greatest/fiction/books` | `"ref=x&a=1"` | `/the-greatest/fiction/books?ref=x&a=1` |
| keeps the rc segment | `/v/table/rc/47/the-greatest/horror/books` | `""` | `/rc/47/the-greatest/horror/books` |
| the-greatest-books goes to root | `/v/table/the-greatest-books` | `""` | `/` |
| page 1 goes to root | `/v/grid/page/1` | `""` | `/` |
| other pages keep their number | `/v/grid/page/3` | `""` | `/page/3` |
| collection duplicate goes to the bare slug | `/v/table/women/the-greatest-books` | `""` | `/women` |
| collection the-greatest/books goes to the bare slug | `/v/table/africa/the-greatest/books` | `""` | `/africa` |
| collection duplicate keeps its page | `/v/table/africa/the-greatest/books/page/3` | `""` | `/africa/page/3` |
| collection filter is kept | `/v/table/women/the-greatest/satire/books` | `""` | `/women/the-greatest/satire/books` |
| a bare collection | `/v/grid/africa` | `""` | `/africa` |
| keeps encoded bytes | `/v/table/the-greatest-books/written-by/french%252Cbulgarian/authors` | `""` | `/the-greatest-books/written-by/french%252Cbulgarian/authors` |
| encodes characters URI rejects | `/v/table/the-greatest/a\|b/books` | `""` | `/the-greatest/a%7Cb/books` |
| a trailing slash | `/v/table/` | `""` | `/` |

Also one test that `URI.parse` accepts the result for query string `"q=a|b"` (`assert_nothing_raised { URI.parse(result) }`).

- [ ] **Step 2: Run them to verify they fail**

Run: `mise exec -- bin/rails test test/lib/books/legacy_view_path_test.rb`
Expected: FAIL / ERROR, `uninitialized constant Books::LegacyViewPath`.

- [ ] **Step 3: Implement `Books::LegacyViewPath.target(path:, query_string:)`**

Strip `%r{\A/v/(?:grid|table)}`, then drop a trailing slash. The rules, in order:
- an empty rest, `/the-greatest-books` or `/page/1` gives `/`
- `/<collection>/the-greatest-books` or `/<collection>/the-greatest/books`, with an optional `/page/<n>`, gives `/<collection>` plus `/page/<n>` when present. Collections come from `Collections::Registry.slugs(:books)`.
- anything else gives the rest unchanged.

Percent-encode every character outside the RFC 3986 path set (unreserved, sub-delims, `:`, `@`, `/`, `%`). Leave existing `%XX` sequences alone. Do the same for the query string, which may also keep `?`, `=` and `&`. Append `?query` only when the query string is non-empty. A class comment says why it exists (old site's `scope "(/v/:view_type)"` wrapped root, paging, filters, collections, rc and lists; `URI.parse` in `Redirect#serve`).

- [ ] **Step 4: Run the unit tests to verify they pass**

Run: `mise exec -- bin/rails test test/lib/books/legacy_view_path_test.rb`
Expected: PASS.

- [ ] **Step 5: Write the failing integration tests** in `test/controllers/books/collections_controller_test.rb` (books host):
- `get "/v/table/the-greatest/repatriation,memoir/books?ref=x"` → `assert_response :moved_permanently`, `assert_redirected_to "http://dev-new.thegreatestbooks.org/the-greatest/repatriation,memoir/books?ref=x"`
- `get "/v/grid"` → 301 to `/`
- `get "/v/table/women/the-greatest/satire/books"` → 301 to `/women/the-greatest/satire/books` (today it goes to `/women`)
- `get "/v/table/the-greatest/fiction/books/page/2.turbo_stream"` → 301 to `/the-greatest/fiction/books/page/2.turbo_stream` (the extension is part of the path; `format: false`)
- `get "/v/list/the-greatest/fiction/books"` → `assert_response :not_found`
- keep the existing `/v/grid/africa` → `/africa` test unchanged.

- [ ] **Step 6: Run them to verify the new ones fail**

Run: `mise exec -- bin/rails test test/controllers/books/collections_controller_test.rb`
Expected: the new tests FAIL with 404s, and the satire test redirects to `/women`.

- [ ] **Step 7: Replace the two `v/:view_type/:collection` routes** at the end of the books block with:
- `get "v/:view_type", to: redirect("/", status: 301), constraints: {view_type: /grid|table/}`
- `get "v/:view_type/*rest", format: false, constraints: {view_type: /grid|table/}, to: redirect(status: 301) { |_params, req| Books::LegacyViewPath.target(path: req.path, query_string: req.query_string) }`

Add a comment saying these must stay below the `v/:view_type/lists...` routes in this block (the `searches` ones are global and come earlier).

- [ ] **Step 8: Run the integration tests and the guards that must still win**

Run: `mise exec -- bin/rails test test/controllers/books/collections_controller_test.rb test/controllers/books/lists_controller_test.rb test/controllers/saved_searches_controller_test.rb test/lib/books/legacy_view_path_test.rb`
Expected: PASS.

- [ ] **Step 9: Commit**

```bash
git add app/lib/books/legacy_view_path.rb test/lib/books/legacy_view_path_test.rb config/routes.rb test/controllers/books/collections_controller_test.rb
git commit -m "Books: 301 the old site's /v/grid and /v/table prefix to the bare path"
```

---

### Task 2: Root icons on the books host

**Files:**
- Modify: `config/routes.rb` (books block, next to `ads.txt` at about line 1349)
- Test: `test/integration/books/icons_test.rb`

**Interfaces:** none.

- [ ] **Step 1: Write the failing tests** in `test/integration/books/icons_test.rb`:
- `get "/favicon.ico"` → 301, Location ends with `/icons/books/favicon.ico`
- `get "/apple-touch-icon.png"` → 301, Location ends with `/icons/books/apple-touch-icon.png`
- `get "/apple-touch-icon-precomposed.png"` → 301, Location ends with `/icons/books/apple-touch-icon.png`
- On the music host, `get "/favicon.ico"` → `assert_response :not_found`. This shows the books route does not leak into music.

- [ ] **Step 2: Run to verify the books ones fail**

Run: `mise exec -- bin/rails test test/integration/books/icons_test.rb`
Expected: the three books tests FAIL with 404. The music test passes.

- [ ] **Step 3: Add three `redirect(..., status: 301)` routes** in the books block with `format: false`. Add a one-line comment: the layout links `/icons/books/` and these are for clients that ask the root anyway; Cloudflare caches `.ico`/`.png` 301s.

- [ ] **Step 4: Run to verify they pass**

Run: `mise exec -- bin/rails test test/integration/books/icons_test.rb`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add config/routes.rb test/integration/books/icons_test.rb
git commit -m "Books: answer /favicon.ico and the apple-touch icons at the root"
```

---

### Task 3: Legacy ids follow merges; ranking_details and all_books

**Files:**
- Create: `app/controllers/concerns/books/legacy_record_lookup.rb`
- Modify: `app/controllers/books/legacy_books_controller.rb`, `app/controllers/books/legacy_authors_controller.rb`
- Modify: `config/routes.rb` (legacy block, about lines 1228-1264)
- Modify: `docs/features/record-merge.md` ("Redirects (books)" section)
- Test: `test/controllers/books/legacy_books_controller_test.rb`, `test/controllers/books/legacy_authors_controller_test.rb`

**Interfaces:**
- Produces: `Books::LegacyRecordLookup#find_legacy!(model, id) -> ActiveRecord::Base` (a private instance method of a concern). `model` is `Books::Book` or `Books::Author`. It returns the live record for `id`, or for the end of its `record_redirects` chain (`item_type: model.name`). It raises `ActiveRecord::RecordNotFound` when the chain hits a `nil` `to_id`, a missing redirect, or more than `MAX_HOPS = 10` hops.

- [ ] **Step 1: Write the failing tests.** Create redirect rows with `RecordRedirect.create!(item_type:, from_id:, to_id:)` and use ids that no record holds (e.g. `999_000_001`).

`legacy_books_controller_test.rb`:
- "a merged-away id redirects to the book it was merged into": row `Books::Book 999000001 → @book.id`; `get "/books/999000001"` → 301 to `/book/#{@book.slug}`
- "follows a chain of merges": `999000001 → 999000002`, `999000002 → @book.id` → 301 to `@book`
- "a deleted id 404s": row with `to_id: nil` → 404
- "a redirect cycle 404s": `999000001 → 999000002`, `999000002 → 999000001` → 404
- "ranking_details redirects to the book": `get "/books/#{@book.id}/ranking_details"` → 301 to `/book/#{@book.slug}`; and `get "/rc/52/books/#{@book.id}/ranking_details"` → same
- "an author redirect row does not redirect a book": row `Books::Author 999000001 → books_authors(:tolstoy).id`; `get "/books/999000001"` → 404

`legacy_authors_controller_test.rb`:
- change "redirects the legacy all_books url to the slug url" to expect `/author/#{@author.slug}/all-books`
- "a merged-away id redirects to the survivor": row `Books::Author 999000001 → @author.id`; `/authors/999000001` → 301 to `/author/#{@author.slug}`; `/authors/999000001/all_books` → 301 to `/author/#{@author.slug}/all-books`
- "a deleted author id 404s": `to_id: nil` → 404

- [ ] **Step 2: Run to verify they fail**

Run: `mise exec -- bin/rails test test/controllers/books/legacy_books_controller_test.rb test/controllers/books/legacy_authors_controller_test.rb`
Expected: the merge, chain, ranking_details and all-books tests FAIL (404, or a redirect to the author page). The deleted and cycle tests already pass.

- [ ] **Step 3: Implement the concern** with `find_legacy!(model, id)` as specified in Interfaces. Each hop is `model.find_by(id:)`, never `find`: friendly_id resolves slugs first. Keep the existing controller comments on that. Then:
- `LegacyBooksController#show` uses `find_legacy!(Books::Book, params[:id])`.
- `LegacyAuthorsController#show` uses `find_legacy!(Books::Author, params[:id])`. Add `#all_books`, which redirects 301 to `author_all_books_path(author.slug)`.

- [ ] **Step 4: Routes.** Inside the existing `scope "(/rc/:ranking_configuration_id)"` that holds `books/:id`, add `get "books/:id/ranking_details", to: "books/legacy_books#show", constraints: {id: /\d+/}`. Point `authors/:id/all_books` at `books/legacy_authors#all_books`.

- [ ] **Step 5: Run to verify they pass**

Run: same command as Step 2.
Expected: PASS.

- [ ] **Step 6: Doc.** In `docs/features/record-merge.md` "Redirects (books)", add one sentence. The old site's `/books/<id>`, `/items/<id>`, `/authors/<id>` and `/authors/<id>/all_books` addresses follow these rows to the survivor (`Books::LegacyRecordLookup`), and a deleted record's address 404s. `docs/manifest.yml` needs no change, because the doc's subject is unchanged.

- [ ] **Step 7: Commit**

```bash
git add app/controllers/concerns/books/legacy_record_lookup.rb app/controllers/books/legacy_books_controller.rb app/controllers/books/legacy_authors_controller.rb config/routes.rb docs/features/record-merge.md test/controllers/books/legacy_books_controller_test.rb test/controllers/books/legacy_authors_controller_test.rb
git commit -m "Books: legacy book and author ids follow merges; ranking_details and all_books"
```

---

### Task 4: Browser check exempts link previews and the 404 page

**Files:**
- Modify: `app/controllers/application_controller.rb:3`
- Modify: `app/controllers/errors_controller.rb`
- Test: `test/controllers/books/books_controller_test.rb`, `test/controllers/errors_controller_test.rb`

**Interfaces:**
- Produces: `ApplicationController#browser_check_exempt? -> Boolean` (private). It is true when `request.user_agent` matches `LINK_PREVIEW_AGENTS = /facebookexternalhit|Facebot|Twitterbot|Slackbot|Discordbot|LinkedInBot|WhatsApp|TelegramBot/i`. `ErrorsController` overrides it to return `true`.

- [ ] **Step 1: Write the failing tests.**

Use these user-agent strings:
- `IMESSAGE_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_11_1) AppleWebKit/601.2.4 (KHTML, like Gecko) Version/9.0.1 Safari/601.2.4 facebookexternalhit/1.1 Facebot Twitterbot/1.0"`
- `OLD_SAFARI_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_11_1) AppleWebKit/601.2.4 (KHTML, like Gecko) Version/9.0.1 Safari/601.2.4"`
- `OLD_CHROME_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/99.0.4844.51 Safari/537.36"`

Tests:
- `books_controller_test.rb`, "a link-preview fetcher gets the book page": `get "/book/#{@book.slug}", headers: {"User-Agent" => IMESSAGE_UA}` → `assert_response :success`
- `books_controller_test.rb`, "an old browser still gets the unsupported-browser page": same with `OLD_SAFARI_UA` → `assert_response :not_acceptable`
- `errors_controller_test.rb`, "an old browser on an unknown path gets a 404": books host, `get "/no-such-page-anywhere", headers: {"User-Agent" => OLD_CHROME_UA}` → `assert_response :not_found`

- [ ] **Step 2: Run to verify they fail**

Run: `mise exec -- bin/rails test test/controllers/books/books_controller_test.rb test/controllers/errors_controller_test.rb`
Expected: the preview test and the error-page test FAIL with 406. The old-Safari test passes.

- [ ] **Step 3: Implement.** Change the gate to `allow_browser versions: :modern, unless: :browser_check_exempt?`, and define the constant and predicate as specified in Interfaces. Add a comment: the useragent gem reads the iMessage preview UA as Safari 9.0.1, not a bot. Add the `true` override in `ErrorsController`, with a comment that a dead URL is a 404 for every client.

- [ ] **Step 4: Run to verify they pass**

Run: same as Step 2.
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/controllers/application_controller.rb app/controllers/errors_controller.rb test/controllers/books/books_controller_test.rb test/controllers/errors_controller_test.rb
git commit -m "Let link-preview fetchers past the browser check; 404 page answers 404 to all"
```

---

### Task 5: Canonical link on book pages

**Files:**
- Modify: `app/views/books/books/show.html.erb` (the `content_for` block at the top)
- Test: `test/controllers/books/books_controller_test.rb`

**Interfaces:** none. The layout renders `content_for :canonical_url` (`app/views/layouts/books/application.html.erb:10-11`) and `og:url` reads it.

- [ ] **Step 1: Write the failing tests:**
- "the canonical link is the bare book path": `get "/book/#{@book.slug}?ref=x"` → `assert_equal "http://dev-new.thegreatestbooks.org/book/#{@book.slug}", css_select("link[rel=canonical]").first["href"]`
- "the canonical link drops the ranking configuration": `get "/rc/#{@rc.id}/book/#{@book.slug}"` → same href

- [ ] **Step 2: Run to verify they fail**

Run: `mise exec -- bin/rails test test/controllers/books/books_controller_test.rb`
Expected: FAIL. `css_select(...).first` is nil, which raises `NoMethodError`.

- [ ] **Step 3: Add `content_for :canonical_url, request.base_url + book_path(@book.slug)`**. Pass no `ranking_configuration_id`: the route's optional scope must not carry the current rc into the path. If `book_path` picks it up from the request's path params, pass `ranking_configuration_id: nil`.

- [ ] **Step 4: Run to verify they pass**

Run: same as Step 2.
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/views/books/books/show.html.erb test/controllers/books/books_controller_test.rb
git commit -m "Books: canonical link on book pages"
```

---

### Task 6: Full verification

- [ ] **Step 1:** Run `mise exec -- bin/rails test`. Expected: 0 failures, 0 errors, and no new warning lines beyond the two known upstream sources.
- [ ] **Step 2:** Run `mise exec -- bundle exec standardrb`. Expected: no offenses. Use `--fix` for autocorrectable ones, then commit.
- [ ] **Step 3:** No Playwright test: this adds no page or flow, only redirects and a head tag. No system tests: there is no UI change. Say both in the report.
