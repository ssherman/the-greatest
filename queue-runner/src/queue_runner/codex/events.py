"""Read a finished session: the exec event stream and the structured report."""

from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path

REPORT_FIELDS = ("queue", "claimed", "finished", "skipped", "unfinished", "note")
COUNT_FIELDS = ("claimed", "finished", "skipped", "unfinished")


@dataclass(frozen=True)
class Report:
    queue: str
    claimed: int
    finished: int
    skipped: int
    unfinished: int
    note: str


@dataclass(frozen=True)
class SessionOutcome:
    report: Report | None
    input_tokens: int
    cached_input_tokens: int
    output_tokens: int
    usage_limited: bool
    failed: bool
    error: str | None


def _is_count(value) -> bool:
    return isinstance(value, int) and not isinstance(value, bool) and value >= 0


def _read_report(path: Path) -> Report | None:
    try:
        raw = json.loads(Path(path).read_text())
    except (OSError, ValueError):
        return None
    if not isinstance(raw, dict) or set(raw) != set(REPORT_FIELDS):
        return None
    if not all(_is_count(raw[name]) for name in COUNT_FIELDS):
        return None
    if not isinstance(raw["queue"], str) or not isinstance(raw["note"], str):
        return None
    return Report(**raw)


def _read_events(path: Path) -> list[dict]:
    events = []
    try:
        lines = Path(path).read_text(errors="replace").splitlines()
    except OSError:
        return events
    for line in lines:
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if isinstance(event, dict):
            events.append(event)
    return events


def _error_text(event: dict) -> str | None:
    error = event.get("error")
    message = error.get("message") if isinstance(error, dict) else error
    message = message or event.get("message")
    return message if isinstance(message, str) else None


def parse_session(events_path: Path, report_path: Path) -> SessionOutcome:
    totals = {"input_tokens": 0, "cached_input_tokens": 0, "output_tokens": 0}
    completed = False
    turn_failed = False
    errors: list[str] = []
    for event in _read_events(events_path):
        kind = event.get("type")
        if kind == "turn.completed":
            completed = True
            usage = event.get("usage")
            if isinstance(usage, dict):
                for name in totals:
                    value = usage.get(name)
                    if isinstance(value, int) and not isinstance(value, bool):
                        totals[name] += value
        elif kind in ("turn.failed", "error"):
            turn_failed = turn_failed or kind == "turn.failed"
            errors.append(_error_text(event) or f"{kind} event")
        # Items of type "error" are warnings from Codex itself; they never fail a session.

    usage_limited = any("usage limit" in text.lower() for text in errors)
    report = _read_report(report_path)
    # A top-level error event can precede a turn that still finishes and reports; only a failed
    # turn, no completed turn, or no valid report makes the session a failure.
    if turn_failed:
        error = errors[-1] if errors else "turn failed"
    elif not completed:
        error = errors[-1] if errors else "session ended without a completed turn"
    elif report is None:
        error = "report file missing or invalid"
    else:
        error = None
    return SessionOutcome(
        report=report,
        input_tokens=totals["input_tokens"],
        cached_input_tokens=totals["cached_input_tokens"],
        output_tokens=totals["output_tokens"],
        usage_limited=usage_limited,
        failed=error is not None,
        error=error,
    )
