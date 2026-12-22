"""Export the final reports of earlier Codex sessions that list catalogue problems.

Feeds the findings_backlog triage prompt: sessions finished before agents could file
corrections often ended with "worth reviewing separately" and nothing was done about it.
"""

from __future__ import annotations

import json
import re
from collections.abc import Iterator
from datetime import date
from pathlib import Path

# The same pattern as Services::Corrections::FindingsBacklog::PATTERN in web-app
# (app/lib/services/corrections/findings_backlog.rb). Change the two together.
PATTERN = re.compile(
    "|".join(
        [
            "wrong (author|editor|person|year|title|edition|isbn|book)",
            "(author|editor|translator).{0,30}(wrong|incorrect|should be|is not|not the)",
            "misspell|misspelt|typo",
            "incorrect|wrong|erroneous|misattribut",
            "different person|belongs? to a different",
            "duplicate (record|book|author|entry)|two records",
            "(collection|omnibus).{0,40}(volume|part)|(volume|part).{0,40}(collection|omnibus)",
            "description.{0,40}(wrong|incorrect|error|states|says|claims)",
            "contradict|mismatch|does not match|doesn't match|conflict|namesake",
            "worth reviewing|review separately|reviewed separately|left unchanged|not changed"
            "|did not change|didn't change",
        ]
    ),
    re.IGNORECASE | re.DOTALL,
)


def _agent_text(entry: dict) -> str | None:
    """The assistant text one JSONL entry carries, or None."""
    payload = entry.get("payload")
    if not isinstance(payload, dict):
        return None
    if entry.get("type") == "event_msg" and payload.get("type") == "agent_message":
        message = payload.get("message")
        return message if isinstance(message, str) else None
    if (
        entry.get("type") == "response_item"
        and payload.get("type") == "message"
        and payload.get("role") == "assistant"
    ):
        parts = [
            part.get("text", "")
            for part in payload.get("content") or []
            if isinstance(part, dict) and part.get("type") == "output_text"
        ]
        return "".join(parts) or None
    return None


def last_report(path: Path) -> str | None:
    """The last agent message in a session file."""
    report = None
    with path.open(encoding="utf-8", errors="replace") as handle:
        for line in handle:
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            if isinstance(entry, dict):
                text = _agent_text(entry)
                if text:
                    report = text
    return report


def _session_date(sessions_dir: Path, path: Path) -> date:
    """The day from the YYYY/MM/DD folders, else the file's modification day."""
    try:
        year, month, day = path.relative_to(sessions_dir).parts[:3]
        return date(int(year), int(month), int(day))
    except ValueError:
        return date.fromtimestamp(path.stat().st_mtime)


def extract_findings(sessions_dir: Path, since: date | None = None) -> Iterator[dict]:
    """Yield {session, date, report} for each session whose last message lists a problem."""
    for path in sorted(sessions_dir.rglob("rollout-*.jsonl")):
        day = _session_date(sessions_dir, path)
        if since and day < since:
            continue
        report = last_report(path)
        if report and PATTERN.search(report):
            yield {"session": path.stem, "date": day.isoformat(), "report": report}
