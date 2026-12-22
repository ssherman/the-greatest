"""The end-of-run summary: what each session did, what the run cost, why it stopped."""

from __future__ import annotations

from datetime import datetime

from queue_runner.codex.container import report_path
from queue_runner.codex.usage import Usage
from queue_runner.runner import RunSummary

USAGE_STOPS = ("usage_threshold", "usage_limited")


def local_time(moment: datetime) -> str:
    return moment.astimezone().strftime("%a %H:%M")


def tokens_per_row(summary: RunSummary) -> dict[str, int]:
    """Input tokens per row worked (finished + skipped), per queue; queues with no rows omitted."""
    tokens: dict[str, int] = {}
    rows: dict[str, int] = {}
    for spec, outcome in summary.sessions:
        key = spec.queue.key
        tokens[key] = tokens.get(key, 0) + outcome.input_tokens
        report = outcome.report
        rows[key] = rows.get(key, 0) + (report.finished + report.skipped if report else 0)
    return {key: tokens[key] // count for key, count in rows.items() if count > 0}


def _percent(usage: Usage) -> str:
    return f"{usage.used_percent:.0f}%"


def _usage_line(summary: RunSummary) -> str | None:
    start, end = summary.usage_start, summary.usage_end
    if start is None and end is None:
        return None
    parts = [f"{_percent(start)} → {_percent(end)}" if start and end else _percent(start or end)]
    resets = (end or start).resets_at
    line = f"Codex weekly {parts[0]}"
    return f"{line}, resets {local_time(resets)}" if resets else line


def _stop_line(summary: RunSummary) -> str:
    if summary.stop_kind in USAGE_STOPS:
        usage = summary.usage_end
        detail = f"usage at {_percent(usage)}" if usage else "usage limit reached"
        if usage and usage.resets_at:
            detail += f", resets {local_time(usage.resets_at)}"
        return f"Stopped: {detail}; top up credits or wait."
    return f"Stopped: {summary.stop_reason}"


def format_summary(summary: RunSummary) -> str:
    lines: list[str] = []
    usage = _usage_line(summary)
    if usage:
        lines.append(usage)
    lines.append(_stop_line(summary))
    if summary.dropped:
        lines.append("Dropped queues:")
        lines.extend(f"  {key}: {reason}" for key, reason in sorted(summary.dropped.items()))
    if summary.sessions:
        lines.append("Sessions:")
    for spec, outcome in summary.sessions:
        if outcome.failed:
            what = f"failed: {outcome.error}"
        elif outcome.report is None:
            what = "no report"
        else:
            r = outcome.report
            what = f"finished {r.finished}, skipped {r.skipped}, unfinished {r.unfinished}"
        lines.append(f"{spec.session_id}  {what}  {report_path(spec)}")
    per_row = tokens_per_row(summary)
    if per_row:
        lines.append("Tokens per row (input):")
        lines.extend(f"  {key}: {count}" for key, count in sorted(per_row.items()))
    return "\n".join(lines) + "\n"
