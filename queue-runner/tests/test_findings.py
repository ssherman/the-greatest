import json
import re
from datetime import date
from pathlib import Path

from typer.testing import CliRunner

from queue_runner import cli
from queue_runner.findings import PATTERN, extract_findings

SESSIONS = Path(__file__).parent / "fixtures" / "sessions"


def test_extracts_reports_that_list_issues():
    found = {f["session"]: f for f in extract_findings(SESSIONS)}
    assert sorted(found) == [
        "rollout-2026-12-01T10-00-00-aaa",
        "rollout-2026-12-10T10-00-00-bbb",
    ]
    assert "wrong author linked" in found["rollout-2026-12-01T10-00-00-aaa"]["report"]
    assert found["rollout-2026-12-10T10-00-00-bbb"]["date"] == "2026-12-10"


def test_ignores_sessions_without_issues():
    # the last message of ccc is clean even though an earlier one named a problem
    sessions = {f["session"] for f in extract_findings(SESSIONS)}
    assert "rollout-2026-12-15T10-00-00-ccc" not in sessions


def test_since_filters_by_date():
    found = list(extract_findings(SESSIONS, since=date(2026, 12, 5)))
    assert [f["session"] for f in found] == ["rollout-2026-12-10T10-00-00-bbb"]


def test_cli_writes_jsonl():
    result = CliRunner().invoke(
        cli.app,
        ["findings-from-sessions", "--sessions-dir", str(SESSIONS), "--since", "2026-12-05"],
    )
    assert result.exit_code == 0, result.output
    rows = [json.loads(line) for line in result.stdout.splitlines()]
    assert [r["session"] for r in rows] == ["rollout-2026-12-10T10-00-00-bbb"]
    assert set(rows[0]) == {"session", "date", "report"}


def test_cli_fails_on_a_missing_folder(tmp_path):
    result = CliRunner().invoke(
        cli.app, ["findings-from-sessions", "--sessions-dir", str(tmp_path / "nope")]
    )
    assert result.exit_code == 2


def test_pattern_matches_the_ruby_constant():
    ruby = Path(__file__).parents[2] / "web-app/app/lib/services/corrections/findings_backlog.rb"
    text = ruby.read_text()
    block = text[text.index("PATTERN = [") : text.index('].join("|")')]
    parts = re.findall(r'^\s*"(.*)",?$', block, re.MULTILINE)
    assert "|".join(parts) == PATTERN.pattern


def test_pattern_matches_wrong_person_notes():
    for note in [
        "The linked author dates belong to a different person.",
        "The catalog credits the wrong translator.",
        "Misattributed to the essayist.",
        "An erroneous link.",
    ]:
        assert PATTERN.search(note), note
