import json
from pathlib import Path

from queue_runner.codex.events import parse_session

FIXTURES = Path(__file__).parent.parent / "fixtures"
OK = FIXTURES / "session_ok.jsonl"


def test_parse_session_ok():
    outcome = parse_session(OK, FIXTURES / "session_ok.report.json")

    assert not outcome.failed
    assert outcome.error is None
    assert outcome.report.queue == "author_facts"
    assert outcome.report.claimed == 0
    assert (outcome.input_tokens, outcome.cached_input_tokens, outcome.output_tokens) == (
        34816,
        22649,
        156,
    )
    assert not outcome.usage_limited


def test_parse_session_sums_tokens_across_turns(tmp_path):
    events = tmp_path / "e.jsonl"
    turn = {
        "type": "turn.completed",
        "usage": {"input_tokens": 10, "cached_input_tokens": 4, "output_tokens": 2},
    }
    events.write_text((json.dumps(turn) + "\n") * 2)

    outcome = parse_session(events, FIXTURES / "session_ok.report.json")

    assert (outcome.input_tokens, outcome.cached_input_tokens, outcome.output_tokens) == (20, 8, 4)


def test_parse_session_without_report_is_failure(tmp_path):
    missing = parse_session(OK, tmp_path / "nope.json")
    bad = tmp_path / "bad.json"
    bad.write_text('{"queue": "x", "claimed": -1}')

    assert missing.failed and missing.report is None
    assert parse_session(OK, bad).failed
    assert parse_session(OK, bad).report is None


def test_parse_session_rejects_wrongly_typed_report(tmp_path):
    report = json.loads((FIXTURES / "session_ok.report.json").read_text())
    report["finished"] = "1"
    path = tmp_path / "r.json"
    path.write_text(json.dumps(report))

    assert parse_session(OK, path).report is None


def test_parse_session_usage_limit():
    outcome = parse_session(FIXTURES / "session_usage_limit.jsonl", FIXTURES / "nope.json")

    assert outcome.usage_limited
    assert outcome.failed
    assert "usage limit" in outcome.error


def test_warning_items_are_not_failures(tmp_path):
    events = tmp_path / "e.jsonl"
    warning = {
        "type": "item.completed",
        "item": {"type": "error", "severity": "warning", "message": "x"},
    }
    done = {
        "type": "turn.completed",
        "usage": {"input_tokens": 1, "cached_input_tokens": 0, "output_tokens": 1},
    }
    events.write_text(json.dumps(warning) + "\n" + json.dumps(done) + "\n")

    assert not parse_session(events, FIXTURES / "session_ok.report.json").failed


def test_no_completed_turn_is_failure(tmp_path):
    events = tmp_path / "e.jsonl"
    events.write_text('{"type":"turn.started"}\nnot json\n')

    outcome = parse_session(events, FIXTURES / "session_ok.report.json")

    assert outcome.failed
    assert not outcome.usage_limited


def test_error_event_before_a_completed_turn_with_report_is_not_failed(tmp_path):
    events = tmp_path / "e.jsonl"
    error = {"type": "error", "message": "stream hiccup, retrying"}
    done = {
        "type": "turn.completed",
        "usage": {"input_tokens": 1, "cached_input_tokens": 0, "output_tokens": 1},
    }
    events.write_text(json.dumps(error) + "\n" + json.dumps(done) + "\n")

    outcome = parse_session(events, FIXTURES / "session_ok.report.json")

    assert not outcome.failed
    assert not outcome.usage_limited


def test_missing_events_file_is_failure(tmp_path):
    outcome = parse_session(tmp_path / "nope.jsonl", FIXTURES / "session_ok.report.json")

    assert outcome.failed
    assert outcome.input_tokens == 0


def test_turn_failed_without_usage_limit_text(tmp_path):
    events = tmp_path / "e.jsonl"
    events.write_text('{"type":"turn.failed","error":{"message":"model overloaded"}}\n')

    outcome = parse_session(events, FIXTURES / "session_ok.report.json")

    assert outcome.failed
    assert not outcome.usage_limited
    assert outcome.error == "model overloaded"
