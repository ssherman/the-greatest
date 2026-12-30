# Open Library Agent Tools, Part 1: Service Routes — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add three read-only routes to the Open Library data service so the admin lookup tools in part 2 can read one edition by key, a page of a work's editions, and a page of an author's works.

**Architecture:** All three live in `data-sources/src/openlibrary/api/retrieval.py` beside the routes they extend, reuse its redirect helpers, and take no resolve slot. The row-to-record code inside `_fetch_editions_for_terminal` is extracted once and shared, so the unpaged route's answer cannot drift from the paged one.

**Tech Stack:** Python 3.12, FastAPI, DuckDB over Parquet, pytest, ruff. `uv` with a committed lockfile.

**Spec:** `docs/superpowers/specs/2026-12-29-open-library-agent-tools-design.md` (section 1, and section 8 for shipping).

## Global Constraints

- Run every Python command from `data-sources/`. Install with `uv sync --locked --extra fetcher --extra recommender --extra worldcat --extra wikidata`.
- Checks before every commit: `uv run pytest tests/openlibrary -q`, `uv run ruff check .`, `uv run ruff format --check .`. Line length is 100.
- `GET /works/{work_key}/editions` and `GET /authors/{author_key}/works` keep their exact responses. Their existing tests pass unmodified.
- No artifact change: no new table, no sort change, no `PIPELINE_VERSION` bump.
- A missing record is `404 {"detail": "unknown <thing>: <key>"}`. Part 2 tells "no such record" from "no such route" by that `unknown ` prefix, so the wording is a contract.
- None of the three routes takes a resolve slot or a deadline.
- The repository is public: comments and docs say what the code does, nothing about another site's terms or blocking.
- Work on branch `worktree-open-library-agent-tools`. Never commit to `main`. Do not push or open a PR without asking Shane.
- Commit messages end with `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.

## Review Focus

1. **An edition key that was merged into another edition** must answer with the surviving edition, not 404. Edition redirect rows carry `is_dangling = NULL`, so any reuse of a `NOT is_dangling` filter silently drops all of them. (Task 1)
2. **An edition redirect whose target the artifact does not hold** (78 measured) and **a cyclic one** (25 measured) must be a 404, not a 500 and not the wrong edition. (Task 1)
3. **An edition with no work** (1,944,261 rows have a NULL `work_key`) must answer 200 with `work: null`. (Task 1)
4. **A page past the end** must answer 200 with an empty list and the true `total`, for both paged routes. (Tasks 2, 3)
5. **A filter that matches nothing** (`language=zzz`, `year=1`) must answer 200 with `total: 0`, not 404: the work exists. (Task 2)

## File Structure

| File | Responsibility |
|---|---|
| `data-sources/src/openlibrary/api/retrieval.py` | The three routes, their models and fetch functions |
| `data-sources/tests/openlibrary/test_api_edition_lookup.py` (new) | Deterministic tests over a hand-built version directory: edition redirects, null and stale work keys, stale-key editions in a page |
| `data-sources/tests/openlibrary/test_api_retrieval.py` | Route-level tests against the fixture artifact |
| `data-sources/tests/openlibrary/test_api_author_redirects.py` | The shelf total over its existing hand-built tables |
| `docs/features/open-library-data-service.md`, `docs/manifest.yml`, `AGENTS.md` | The routes, their cost, the reworded boundary |

The fixture corpus (`tests/fixtures/redirects.txt`) holds **no** edition redirects, which is why Task 1 needs hand-built tables. `test_api_author_redirects.py` is the pattern to copy: a dict of `SELECT * FROM (VALUES …)` statements written to Parquet under a temp version directory, wrapped in `ArtifactPaths`.

---

### Task 1: `GET /editions/{edition_key}`

**Files:**
- Modify: `data-sources/src/openlibrary/api/retrieval.py`
- Create: `data-sources/tests/openlibrary/test_api_edition_lookup.py`
- Modify: `data-sources/tests/openlibrary/test_api_retrieval.py`

**Interfaces:**
- Consumes: `resolve_work_key(cur, paths, key) -> tuple[str | None, list[str]]`, `_key`, `EditionRecord`, `Envelope`, `SourceKey` (all existing).
- Produces:
  ```python
  EDITION_KEY_PATTERN = r"^OL\d+M$"

  class EditionDetail(EditionRecord):
      work: SourceKey | None = None
      redirected_from: list[SourceKey] = Field(default_factory=list)

  def _edition_records(cur, paths, edition_rows: list[tuple]) -> list[EditionRecord]
  def fetch_edition(cur, paths, edition_key: str) -> EditionDetail | None

  # GET /editions/{edition_key} -> Envelope[EditionDetail]
  # 404 {"detail": "unknown edition: <key>"}; malformed key 422
  ```
  `_edition_records` takes rows in the column order `_fetch_editions_for_terminal` selects today (`edition_key, title, subtitle, publish_year, publish_date_raw, language_code, page_count, publisher, physical_format, edition_name, series`) and returns them as records with identifiers joined, in the order given. Task 2 uses it.

- [ ] **Step 1: Write the hand-built tables and the failing tests** in `tests/openlibrary/test_api_edition_lookup.py`

Tables (columns as the real artifact has them; write only these):

```python
_TABLES = {
    "works": "SELECT * FROM (VALUES ('OL10W', 'The Sea Wolf')) t(work_key, title)",
    "editions": """
        SELECT * FROM (VALUES
            ('OL1M', 'OL10W', 'The Sea Wolf', NULL::VARCHAR, 1904, '1904', 'eng', 366, 'Macmillan',
             'Hardcover', NULL::VARCHAR, []::VARCHAR[]),
            ('OL2M', 'OL19W', 'Der Seewolf', NULL::VARCHAR, 1926, '1926', 'ger', NULL::INTEGER,
             NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, []::VARCHAR[]),
            ('OL3M', NULL::VARCHAR, 'Orphan', NULL::VARCHAR, NULL::INTEGER, NULL::VARCHAR,
             NULL::VARCHAR, NULL::INTEGER, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, []::VARCHAR[]),
            ('OL4M', 'OL77W', 'Work not held', NULL::VARCHAR, 1950, '1950', 'eng', NULL::INTEGER,
             NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, []::VARCHAR[])
        ) t(edition_key, work_key, title, subtitle, publish_year, publish_date_raw, language_code,
            page_count, publisher, physical_format, edition_name, series)
    """,
    # OL9M merged into OL1M. OL8M is a cycle. OL7M points at an edition the
    # artifact lacks. Edition rows carry is_dangling = NULL, as the build writes them.
    "redirects": """
        SELECT * FROM (VALUES
            ('edition', 'OL9M', 'OL1M', 1::SMALLINT, false, NULL::BOOLEAN),
            ('edition', 'OL8M', 'OL8M', 2::SMALLINT, true, NULL::BOOLEAN),
            ('edition', 'OL7M', 'OL70M', 1::SMALLINT, false, NULL::BOOLEAN),
            ('work', 'OL19W', 'OL10W', 1::SMALLINT, false, false)
        ) t(entity, source_key, terminal_key, depth, is_cycle, is_dangling)
    """,
    "identifiers": """
        SELECT * FROM (VALUES
            ('isbn13', '9780000000019', 'OL1M', 'OL10W', true),
            ('isbn13', '9780000000002', 'OL1M', 'OL10W', true),
            ('isbn10', '0000000019', 'OL1M', 'OL10W', true)
        ) t(id_type, value, edition_key, work_key, checksum_ok)
    """,
}
```

Tests, each calling `fetch_edition(cur, paths, key)`:

```python
def test_an_edition_carries_its_work_and_sorted_identifiers(tables):
    record = fetch_edition(*tables, "OL1M")
    assert record.key.key == "OL1M"
    assert record.work.key == "OL10W"
    assert record.isbn13 == ["9780000000002", "9780000000019"]
    assert record.isbn10 == ["0000000019"]
    assert record.redirected_from == []

def test_a_merged_edition_key_answers_with_the_edition_it_merged_into(tables):
    record = fetch_edition(*tables, "OL9M")
    assert record.key.key == "OL1M"
    assert [k.key for k in record.redirected_from] == ["OL9M"]

def test_a_redirect_to_an_edition_the_artifact_lacks_is_unknown(tables):
    assert fetch_edition(*tables, "OL7M") is None

def test_a_cyclic_edition_redirect_is_unknown(tables):
    assert fetch_edition(*tables, "OL8M") is None

def test_an_editions_stale_work_key_resolves_to_the_terminal_work(tables):
    assert fetch_edition(*tables, "OL2M").work.key == "OL10W"

def test_an_edition_with_no_work_has_a_null_work(tables):
    record = fetch_edition(*tables, "OL3M")
    assert record.key.key == "OL3M"
    assert record.work is None

def test_an_edition_whose_work_the_artifact_lacks_has_a_null_work(tables):
    assert fetch_edition(*tables, "OL4M").work is None

def test_an_unknown_edition_is_none(tables):
    assert fetch_edition(*tables, "OL999M") is None
```

`tables` is a module fixture returning `(cursor, ArtifactPaths)`, built the way `test_api_author_redirects.py` builds its own.

- [ ] **Step 2: Run them and see them fail**

Run: `uv run pytest tests/openlibrary/test_api_edition_lookup.py -q`
Expected: collection error, `cannot import name 'fetch_edition'`.

- [ ] **Step 3: Extract `_edition_records` from `_fetch_editions_for_terminal`**

Move everything after the first query (the `req_edition_keys` load, the identifiers join, the record building) into `_edition_records`. `_fetch_editions_for_terminal` becomes its query plus `return _edition_records(cur, paths, edition_rows)`.

Run: `uv run pytest tests/openlibrary/test_api_retrieval.py -q`
Expected: every existing test passes unchanged (this is a refactor).

- [ ] **Step 4: Implement `EDITION_KEY_PATTERN`, `EditionDetail`, `fetch_edition` and the route**

`fetch_edition`: (1) look the key up in `redirects` with `entity = 'edition' AND source_key = ? AND NOT is_cycle` and take `terminal_key`, falling back to the key itself. Do not use `_terminal_join` or `_resolve_terminals`: they reject the `edition` entity and filter on `NOT is_dangling`. (2) Select the terminal's row from `editions` (the eleven columns plus `work_key`); no row is `None`. (3) `work` is `resolve_work_key(cur, paths, work_key)[0]` wrapped in `_key`, or `None` when `work_key` is NULL or does not resolve. (4) Build the record through `_edition_records` for the one row, then `EditionDetail(**record.model_dump(), work=…, redirected_from=[_key(requested)] if requested != terminal else [])`.

The route follows `get_work`: `Path(pattern=EDITION_KEY_PATTERN)`, `HTTPException(status_code=404, detail=f"unknown edition: {edition_key}")`.

- [ ] **Step 5: Run the hand-built tests**

Run: `uv run pytest tests/openlibrary/test_api_edition_lookup.py -q`
Expected: 8 passed.

- [ ] **Step 6: Add route tests against the fixture artifact** in `test_api_retrieval.py`

```python
def test_an_edition_is_returned_by_key_with_its_source_version(client, an_edition_with_two_isbn13s):
    work_key, edition_key, expected_isbn13s = an_edition_with_two_isbn13s
    body = client.get(f"/editions/{edition_key}").json()
    assert body["source_version"]["dump_date"]
    assert body["data"]["key"] == {"source": "openlibrary", "key": edition_key}
    assert body["data"]["work"]["key"] == work_key
    assert body["data"]["isbn13"] == expected_isbn13s
    assert body["data"]["redirected_from"] == []

def test_an_edition_by_key_matches_its_row_in_the_works_edition_list(
    client, an_edition_with_two_isbn13s
):
    work_key, edition_key, _ = an_edition_with_two_isbn13s
    listed = next(
        e for e in client.get(f"/works/{work_key}/editions").json()["data"]
        if e["key"]["key"] == edition_key
    )
    detail = client.get(f"/editions/{edition_key}").json()["data"]
    assert {k: detail[k] for k in listed} == listed

def test_an_unknown_edition_is_a_404_that_names_the_key(client):
    response = client.get("/editions/OL999999999M")
    assert response.status_code == 404
    assert response.json() == {"detail": "unknown edition: OL999999999M"}

def test_a_malformed_edition_key_is_a_422(client):
    assert client.get("/editions/OL1W").status_code == 422
```

- [ ] **Step 7: Run all service tests and the linters**

Run: `uv run pytest tests/openlibrary -q && uv run ruff check . && uv run ruff format --check .`
Expected: all pass, no diagnostics.

- [ ] **Step 8: Commit**

```bash
git add data-sources/src/openlibrary/api/retrieval.py data-sources/tests/openlibrary/test_api_edition_lookup.py data-sources/tests/openlibrary/test_api_retrieval.py
git commit -m "Open Library service: look an edition up by key"
```

---

### Task 2: `GET /works/{work_key}/editions/page`

**Files:**
- Modify: `data-sources/src/openlibrary/api/retrieval.py`
- Modify: `data-sources/tests/openlibrary/test_api_retrieval.py`
- Modify: `data-sources/tests/openlibrary/test_api_edition_lookup.py`

**Interfaces:**
- Consumes: `_edition_records` (Task 1), `resolve_work_key`, `_sources_of` (existing).
- Produces:
  ```python
  class EditionPage(BaseModel):
      total: int
      editions: list[EditionRecord]

  def _fetch_edition_page(cur, paths, terminal: str, *, limit: int, offset: int,
                          language: str | None, year: int | None) -> EditionPage

  # GET /works/{work_key}/editions/page?limit=25&offset=0&language=eng&year=1904
  #   limit: Query(25, ge=1, le=100); offset: Query(0, ge=0)
  #   language: str | None = Query(None, min_length=1, max_length=16)   exact language_code
  #   year: int | None = Query(None)                                    exact publish_year
  # -> Envelope[EditionPage]; unknown work is the existing 404 "unknown work: <key>"
  ```

- [ ] **Step 1: Write the failing tests**

In `test_api_retrieval.py`, with a new fixture `a_work_with_editions_in_two_years(fixture_artifact) -> tuple[str, int, int]` returning a work key, one `publish_year` some of its editions have, and how many have it (discover with `GROUP BY work_key, publish_year HAVING count(*) >= 1` over a work with at least two distinct years, `ORDER BY work_key, publish_year LIMIT 1`; assert the row is not None):

```python
def test_an_edition_page_holds_the_same_records_as_the_unpaged_list(
    client, a_work_with_multiple_editions
):
    unpaged = client.get(f"/works/{a_work_with_multiple_editions}/editions").json()["data"]
    assert len(unpaged) <= 100, "pick a smaller fixture work"
    body = client.get(f"/works/{a_work_with_multiple_editions}/editions/page?limit=100").json()
    assert body["source_version"]["dump_date"]
    assert body["data"] == {"total": len(unpaged), "editions": unpaged}

def test_an_edition_page_offset_returns_the_next_slice(client, a_work_with_multiple_editions):
    unpaged = client.get(f"/works/{a_work_with_multiple_editions}/editions").json()["data"]
    page = client.get(
        f"/works/{a_work_with_multiple_editions}/editions/page?limit=1&offset=1"
    ).json()["data"]
    assert page == {"total": len(unpaged), "editions": [unpaged[1]]}

def test_an_edition_page_past_the_end_is_empty_with_the_true_total(
    client, a_work_with_multiple_editions
):
    unpaged = client.get(f"/works/{a_work_with_multiple_editions}/editions").json()["data"]
    page = client.get(
        f"/works/{a_work_with_multiple_editions}/editions/page?offset=100000"
    ).json()["data"]
    assert page == {"total": len(unpaged), "editions": []}

def test_an_edition_page_filters_by_year(client, a_work_with_editions_in_two_years):
    work_key, year, count = a_work_with_editions_in_two_years
    page = client.get(f"/works/{work_key}/editions/page?year={year}&limit=100").json()["data"]
    assert page["total"] == count
    assert {e["publish_year"] for e in page["editions"]} == {year}

def test_an_edition_page_filters_by_language(client, a_work_with_multiple_editions):
    unpaged = client.get(f"/works/{a_work_with_multiple_editions}/editions").json()["data"]
    language = next(e["language_code"] for e in unpaged if e["language_code"])
    expected = [e for e in unpaged if e["language_code"] == language]
    page = client.get(
        f"/works/{a_work_with_multiple_editions}/editions/page?language={language}&limit=100"
    ).json()["data"]
    assert page == {"total": len(expected), "editions": expected}

def test_a_filter_that_matches_nothing_is_an_empty_page_not_a_404(
    client, a_work_with_multiple_editions
):
    page = client.get(f"/works/{a_work_with_multiple_editions}/editions/page?language=zzz")
    assert page.status_code == 200
    assert page.json()["data"] == {"total": 0, "editions": []}

def test_an_edition_page_for_an_unknown_work_is_a_404(client):
    response = client.get("/works/OL999999999W/editions/page")
    assert response.status_code == 404
    assert response.json() == {"detail": "unknown work: OL999999999W"}

@pytest.mark.parametrize("query", ["limit=0", "limit=101", "offset=-1", "language="])
def test_an_edition_page_rejects_out_of_range_paging(client, a_work_with_multiple_editions, query):
    assert client.get(
        f"/works/{a_work_with_multiple_editions}/editions/page?{query}"
    ).status_code == 422
```

If `a_work_with_multiple_editions` has no edition with a language code, the language test must fail loudly, not skip: change the fixture's discovery query to require one.

In `test_api_edition_lookup.py` (hand-built tables, where `OL2M` is filed under the merged-away `OL19W`):

```python
def test_a_page_includes_editions_filed_under_a_merged_work_key(tables):
    cur, paths = tables
    page = _fetch_edition_page(cur, paths, "OL10W", limit=25, offset=0, language=None, year=None)
    assert page.total == 2
    assert [e.key.key for e in page.editions] == ["OL1M", "OL2M"]

def test_a_pages_total_counts_the_filter_not_the_page(tables):
    cur, paths = tables
    page = _fetch_edition_page(cur, paths, "OL10W", limit=1, offset=0, language="ger", year=None)
    assert (page.total, [e.key.key for e in page.editions]) == (1, ["OL2M"])
```

- [ ] **Step 2: Run them and see them fail**

Run: `uv run pytest tests/openlibrary/test_api_retrieval.py tests/openlibrary/test_api_edition_lookup.py -q -k "page"`
Expected: import error for `_fetch_edition_page`, 404s for the route.

- [ ] **Step 3: Implement `EditionPage`, `_fetch_edition_page` and the route**

One `WHERE` shared by the count and the page: `(work_key = ? OR work_key IN {_sources_of(paths, entity="work")})`, plus `AND language_code = ?` and `AND publish_year = ?` only when given. The page query keeps `ORDER BY publish_year NULLS LAST, edition_key` and adds `LIMIT ? OFFSET ?`; its rows go through `_edition_records`, so identifiers are joined for the page only. The route resolves the work with `resolve_work_key` exactly as `get_work_editions` does.

- [ ] **Step 4: Run all service tests and the linters**

Run: `uv run pytest tests/openlibrary -q && uv run ruff check . && uv run ruff format --check .`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add data-sources/src/openlibrary/api/retrieval.py data-sources/tests/openlibrary/
git commit -m "Open Library service: page and filter a work's editions"
```

---

### Task 3: `GET /authors/{author_key}/works/page`, and the docs

**Files:**
- Modify: `data-sources/src/openlibrary/api/retrieval.py`
- Modify: `data-sources/tests/openlibrary/test_api_retrieval.py`
- Modify: `data-sources/tests/openlibrary/test_api_author_redirects.py`
- Modify: `docs/features/open-library-data-service.md`, `docs/manifest.yml`, `AGENTS.md`

**Interfaces:**
- Consumes: `_fetch_shelf(cur, paths, author_terminal, *, limit, offset)`, `fetch_authors`, `_sources_of` (existing).
- Produces:
  ```python
  class ShelfPage(BaseModel):
      total: int
      works: list[ShelfEntry]

  def _count_shelf(cur, paths, author_terminal: str) -> int

  # GET /authors/{author_key}/works/page?limit=25&offset=0
  #   limit: Query(25, ge=1, le=100); offset: Query(0, ge=0)
  # -> Envelope[ShelfPage]; unknown author is the existing 404 "unknown author: <key>"
  ```
  `_count_shelf` counts exactly the rows `_fetch_shelf` pages over: distinct `work_key` from `work_authors` for the terminal and its redirect sources, inner-joined to `works`.

- [ ] **Step 1: Write the failing tests**

In `test_api_retrieval.py`:

```python
def test_a_shelf_page_holds_the_same_works_as_the_unpaged_shelf(
    client, author_with_the_biggest_shelf
):
    shelf = client.get(f"/authors/{author_with_the_biggest_shelf}/works?limit=500").json()["data"]
    assert len(shelf) < 500, "the fixture shelf outgrew this test"
    body = client.get(f"/authors/{author_with_the_biggest_shelf}/works/page?limit=100").json()
    assert body["source_version"]["dump_date"]
    assert body["data"] == {"total": len(shelf), "works": shelf[:100]}

def test_a_shelf_page_offset_returns_the_next_slice(client, author_with_the_biggest_shelf):
    shelf = client.get(f"/authors/{author_with_the_biggest_shelf}/works?limit=500").json()["data"]
    page = client.get(
        f"/authors/{author_with_the_biggest_shelf}/works/page?limit=1&offset=1"
    ).json()["data"]
    assert page == {"total": len(shelf), "works": [shelf[1]]}

def test_a_shelf_page_past_the_end_is_empty_with_the_true_total(
    client, author_with_the_biggest_shelf
):
    shelf = client.get(f"/authors/{author_with_the_biggest_shelf}/works?limit=500").json()["data"]
    page = client.get(
        f"/authors/{author_with_the_biggest_shelf}/works/page?offset=100000"
    ).json()["data"]
    assert page == {"total": len(shelf), "works": []}

def test_a_shelf_page_for_an_unknown_author_is_a_404(client):
    response = client.get("/authors/OL999999999A/works/page")
    assert response.status_code == 404
    assert response.json() == {"detail": "unknown author: OL999999999A"}

@pytest.mark.parametrize("query", ["limit=0", "limit=101", "offset=-1"])
def test_a_shelf_page_rejects_out_of_range_paging(client, author_with_the_biggest_shelf, query):
    assert client.get(
        f"/authors/{author_with_the_biggest_shelf}/works/page?{query}"
    ).status_code == 422
```

In `test_api_author_redirects.py`, against its existing tables (author `OL1A`, with `OL9A` merged into it and `OL11W` filed under both):

```python
def test_the_shelf_total_counts_a_work_filed_under_both_keys_once(tables):
    cur, paths = tables  # use whatever fixture name that module already has
    shelf = _fetch_shelf(cur, paths, "OL1A", limit=500, offset=0)
    assert _count_shelf(cur, paths, "OL1A") == len(shelf)
    assert len({entry.key.key for entry in shelf}) == len(shelf)
```

- [ ] **Step 2: Run them and see them fail**

Run: `uv run pytest tests/openlibrary -q -k "shelf_page or shelf_total"`
Expected: import error for `_count_shelf`, 404s for the route.

- [ ] **Step 3: Implement `ShelfPage`, `_count_shelf` and the route**

The route resolves the author as `get_author_works` does (`fetch_authors`, then `record.key.key` as the terminal).

- [ ] **Step 4: Update the docs**

In `docs/features/open-library-data-service.md`:
- Boundary 3 in "What it is" becomes: "**It is never on a public request path.** Background jobs and admin API calls only, with timeouts and a circuit breaker -- see "Rails client (Increment 5)" below."
- Under "Service, measured", add a subsection "Edition and paged lookups" listing the three routes with their parameters and 404 wording, that none takes a resolve slot, and this measured cost (2026-09-30 artifact, development machine, 8 threads, idle): one edition by key 0.07 to 0.22 s; the identifiers of one edition 0.3 to 0.6 s; the identifiers of a 25-edition page 0.8 s; a filtered page of a 1,146-edition work (`OL52267W`) 0.3 s. Say why: `editions` and `identifiers` are not sorted by edition key, so these are full column scans, and that they slow down while a `/resolve` holds the threads.
- Say that edition redirects are followed with `NOT is_cycle` only, because edition rows carry `is_dangling = NULL`, and that the lookup checks the terminal exists instead.

In `AGENTS.md`, the Python data service paragraph says "it is never on a public request path"; that sentence stays true and stays as is. Check it and change nothing unless it says "background jobs only".

In `docs/manifest.yml`, extend the `open-library-data-service.md` summary to mention the edition and paged lookup routes.

- [ ] **Step 5: Run everything**

Run: `uv run pytest tests/openlibrary -q && uv run ruff check . && uv run ruff format --check .`
Then from `web-app/`: `bin/rails test test/lint/docs_manifest_test.rb`
Expected: all pass.

- [ ] **Step 6: Commit**

```bash
git add data-sources/ docs/features/open-library-data-service.md docs/manifest.yml
git commit -m "Open Library service: page an author's works with a total"
```

---

## After the tasks

1. Whole-branch review (superpowers:requesting-code-review), then ask Shane before pushing and opening the PR. This branch also carries the spec and both plans.
2. After the PR merges, the home server picks `main` up by itself. Then, on the `ol` VM (`ssh pve-ultra 'qm guest exec 110 --timeout 60 -- bash -c "…"'`, output is JSON with the text in `out-data`), with `curl -s -o /dev/null -w "%{http_code} %{time_total}s\n" http://127.0.0.1:8080/<path>`:
   - `/editions/OL3955085M` answers 200.
   - Time `/editions/OL3955085M`, `/works/OL52267W/editions/page?limit=100` and `/authors/OL13066A/works/page?limit=100` three times each **while a `/resolve` is running** (`docker logs --since 1m the-greatest-api-1` shows them; the service has been saturated, so one usually is).
   - The Rails client's retrieval timeout is 10 s. If any of the three is above about 5 s under load, stop and tell Shane before part 2 merges.
3. Part 2 (`2026-12-29-open-library-agent-tools-2-rails.md`) starts from a fresh branch off `main` after this merges.
