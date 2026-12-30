"""`fetch_edition` and `_fetch_edition_page` over a hand-built version directory of Parquet tables.

Only the columns the lookup reads are written. The shapes covered are the ones
the fixture corpus does not pin down: a merged edition key, a cyclic and a
missing-target edition redirect, and editions whose work key is stale, NULL or
not held.
"""

from __future__ import annotations

import duckdb
import pytest

from openlibrary.api.retrieval import _fetch_edition_page, fetch_edition
from openlibrary.pipeline.paths import ArtifactPaths

_TABLES = {
    "works": "SELECT * FROM (VALUES ('OL10W', 'The Sea Wolf')) t(work_key, title)",
    "editions": """
        SELECT * FROM (VALUES
            ('OL1M', 'OL10W', 'The Sea Wolf', NULL::VARCHAR, 1904, '1904', 'eng', 366, 'Macmillan',
             'Hardcover', NULL::VARCHAR, []::VARCHAR[]),
            ('OL2M', 'OL19W', 'Der Seewolf', NULL::VARCHAR, 1926, '1926', 'ger', NULL::INTEGER,
             NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, []::VARCHAR[]),
            ('OL3M', NULL::VARCHAR, 'Orphan', NULL::VARCHAR, NULL::INTEGER, NULL::VARCHAR,
             NULL::VARCHAR, NULL::INTEGER, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR,
             []::VARCHAR[]),
            ('OL4M', 'OL77W', 'Work not held', NULL::VARCHAR, 1950, '1950', 'eng', NULL::INTEGER,
             NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, []::VARCHAR[]),
            ('OL0M', 'OL10W', 'Undated', NULL::VARCHAR, NULL::INTEGER, NULL::VARCHAR,
             NULL::VARCHAR, NULL::INTEGER, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR,
             []::VARCHAR[])
        ) t(edition_key, work_key, title, subtitle, publish_year, publish_date_raw, language_code,
            page_count, publisher, physical_format, edition_name, series)
    """,
    # OL9M merged into OL1M. OL8M is a cycle. OL7M points at an edition the
    # artifact lacks. Non-cyclic edition rows carry is_dangling = NULL and cyclic
    # ones false, as the build writes them. The cycle's terminal is artificial:
    # the real build writes NULL, and OL1M is chosen so that dropping the cycle
    # filter would return OL1M and fail the test.
    "redirects": """
        SELECT * FROM (VALUES
            ('edition', 'OL9M', 'OL1M', 1::SMALLINT, false, NULL::BOOLEAN),
            ('edition', 'OL8M', 'OL1M', 2::SMALLINT, true, false),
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


@pytest.fixture(scope="module")
def tables(tmp_path_factory):
    root = tmp_path_factory.mktemp("edition-lookup")
    paths = ArtifactPaths(root=root, dump_date="2026-07-31")
    paths.version_dir.mkdir(parents=True)
    con = duckdb.connect()
    for name, select in _TABLES.items():
        con.execute(f"COPY ({select}) TO '{paths.table(name)}' (FORMAT PARQUET)")
    cur = con.cursor()
    yield cur, paths
    cur.close()
    con.close()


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


def test_a_page_includes_editions_filed_under_a_merged_work_key(tables):
    cur, paths = tables
    page = _fetch_edition_page(cur, paths, "OL10W", limit=25, offset=0, language=None, year=None)
    assert page.total == 3
    assert [e.key.key for e in page.editions] == ["OL1M", "OL2M", "OL0M"]


def test_a_pages_total_counts_the_filter_not_the_page(tables):
    cur, paths = tables
    page = _fetch_edition_page(cur, paths, "OL10W", limit=1, offset=0, language="ger", year=None)
    assert (page.total, [e.key.key for e in page.editions]) == (1, ["OL2M"])
    page = _fetch_edition_page(cur, paths, "OL10W", limit=1, offset=0, language=None, year=None)
    assert (page.total, [e.key.key for e in page.editions]) == (3, ["OL1M"])
