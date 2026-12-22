from datetime import UTC, datetime
from pathlib import Path

from fakes import failed, queue
from queue_runner.codex.container import SessionSpec, report_path
from queue_runner.codex.events import Report, SessionOutcome
from queue_runner.codex.usage import Usage
from queue_runner.runner import RunSummary
from queue_runner.summary import format_summary, tokens_per_row

RESET = datetime(2026, 12, 22, 14, 0, tzinfo=UTC)


def spec(n, key, run_dir=Path("/runs/20261221-100000")):
    return SessionSpec(f"{n}-{key}", queue(key), "secret-token", run_dir)


def done(finished, skipped, unfinished=0, tokens=100, key="author_facts"):
    report = Report(key, finished + skipped + unfinished, finished, skipped, unfinished, "")
    return SessionOutcome(report, tokens, 0, 0, False, False, None)


def make(sessions, **kw):
    base = dict(
        sessions=sessions,
        dropped={},
        usage_start=Usage(34.0, RESET, 10080, False),
        usage_end=Usage(41.0, RESET, 10080, False),
        stop_reason="no work waiting",
        stop_kind="done",
    )
    return RunSummary(**{**base, **kw})


def local(dt):
    return dt.astimezone().strftime("%a %H:%M")


def test_tokens_per_row():
    summary = make(
        [
            (spec(1, "author_facts"), done(8, 2, tokens=1000)),
            (spec(2, "author_facts"), done(5, 5, tokens=500)),
            (spec(3, "duplicates"), done(0, 0, unfinished=3, tokens=900, key="duplicates")),
            (spec(4, "origin"), done(4, 0, tokens=400, key="origin")),
            (spec(5, "origin"), failed()),
        ]
    )
    assert tokens_per_row(summary) == {"author_facts": 75, "origin": 100}


def test_format_summary_lines():
    s1 = spec(1, "author_facts")
    s2 = spec(2, "duplicates")
    summary = make(
        [(s1, done(8, 2, 1)), (s2, failed("container exited with status 3"))],
        dropped={"origin": "2 failed sessions in a row"},
    )
    text = format_summary(summary)
    assert f"Codex weekly 34% → 41%, resets {local(RESET)}" in text
    line1 = next(line for line in text.splitlines() if line.startswith("1-author_facts"))
    assert "finished 8" in line1 and "skipped 2" in line1 and "unfinished 1" in line1
    assert str(report_path(s1)) in line1
    line2 = next(line for line in text.splitlines() if line.startswith("2-duplicates"))
    assert "failed: container exited with status 3" in line2
    assert "finished" not in line2
    assert "origin: 2 failed sessions in a row" in text
    assert "author_facts" in text.split("Tokens per row")[1]
    assert "secret-token" not in text


def test_format_summary_usage_stop_names_percent_reset_and_advice():
    for kind in ("usage_threshold", "usage_limited"):
        text = format_summary(
            make([], stop_kind=kind, stop_reason="x", usage_end=Usage(82.4, RESET, 10080, False))
        )
        assert "82%" in text
        assert local(RESET) in text
        assert "top up credits or wait" in text


def test_format_summary_other_stop_uses_reason_and_no_advice():
    text = format_summary(make([], stop_kind="auth", stop_reason="the site rejected the token"))
    assert "the site rejected the token" in text
    assert "top up credits" not in text


def test_format_summary_omits_unknown_usage_parts():
    text = format_summary(make([], usage_start=None, usage_end=Usage(41.0, None, None, False)))
    assert "Codex weekly 41%" in text
    assert "→" not in text and "resets" not in text
    assert "Codex weekly" not in format_summary(make([], usage_start=None, usage_end=None))


def test_format_summary_prints_the_tampered_reason():
    reason = "Codex home changed (skills appeared); sessions 1-a, 2-b"
    text = format_summary(make([], stop_reason=reason, stop_kind="tampered"))

    assert f"Stopped: {reason}" in text
