"""`run --follow`: what each session's agent says and does, read from its event log as it grows.

`codex exec --json` writes one event per line to `<run>/<session>.jsonl`. EventTail reads only
complete new lines from that file, and describe() turns the events a person wants to watch (the
agent's messages, its admin tool calls, its shell commands, failures) into one short line each.
Web searches and page opens are shown too. Everything else (token counts, warnings Codex logs at
startup, turn markers, and Codex 0.179's `exec` shell calls, whose event carries no command text)
is left out.
"""

from __future__ import annotations

import json
from pathlib import Path

MESSAGE_LIMIT = 400
ARGS_LIMIT = 140
COMMAND_LIMIT = 120
DETAIL_LIMIT = 160
PREFIX_WIDTH = (
    20  # session ids up to "10-book_submissions" line up; a longer one only shifts its line
)


class EventTail:
    """Reads the complete lines appended to a file since the last read."""

    def __init__(self, path: Path):
        self._path = path
        self._offset = 0
        self._partial = b""

    def read_new(self) -> list[dict]:
        try:
            with open(self._path, "rb") as handle:
                handle.seek(self._offset)
                chunk = handle.read()
        except OSError:
            return []
        self._offset += len(chunk)
        data = self._partial + chunk
        lines = data.split(b"\n")
        self._partial = lines.pop()  # an unfinished last line waits for the next read
        events = []
        for raw in lines:
            try:
                event = json.loads(raw)
            except ValueError:
                continue
            if isinstance(event, dict):
                events.append(event)
        return events


def _clip(text: str, limit: int) -> str:
    text = " ".join(str(text).split())
    return text if len(text) <= limit else text[: limit - 1] + "…"


def _without_leases(value):
    if isinstance(value, dict):
        return {k: _without_leases(v) for k, v in value.items() if k != "lease_token"}
    if isinstance(value, list):
        return [_without_leases(v) for v in value]
    return value


def _args(arguments) -> str:
    if isinstance(arguments, str):
        try:
            arguments = json.loads(arguments)
        except ValueError:
            return _clip(arguments, ARGS_LIMIT)
    if not isinstance(arguments, dict):
        return ""
    parts = []
    for key, value in arguments.items():
        if key == "lease_token":
            continue  # long, and says nothing about what the call does
        if isinstance(value, (dict, list)):
            value = json.dumps(_without_leases(value), ensure_ascii=False)
        parts.append(f"{key}={_clip(value, 60)}")
    return _clip(" ".join(parts), ARGS_LIMIT)


def _failure_detail(item: dict) -> str:
    error = item.get("error")
    if error:
        message = error.get("message", error) if isinstance(error, dict) else error
        return _clip(message, DETAIL_LIMIT)
    for block in (item.get("result") or {}).get("content") or []:
        text = block.get("text") if isinstance(block, dict) else None
        if not text:
            continue
        try:
            problem = json.loads(text)
        except ValueError:
            return _clip(text, DETAIL_LIMIT)
        if isinstance(problem, dict):
            status = problem.get("status")
            detail = problem.get("detail") or problem.get("title") or ""
            return _clip(f"{status} {detail}".strip(), DETAIL_LIMIT)
    return ""


def describe(event: dict) -> str | None:
    """One line for an event worth showing, or None."""
    kind = event.get("type")
    if kind == "turn.failed":
        error = event.get("error") or {}
        return f"⚠ turn failed: {_clip(error.get('message', error), DETAIL_LIMIT)}"
    if kind == "error":
        return f"⚠ {_clip(event.get('message', ''), DETAIL_LIMIT)}"
    if kind != "item.completed":
        return None
    item = event.get("item") or {}
    item_type = item.get("type")
    if item_type == "agent_message":
        text = item.get("text") or ""
        return f"💬 {_clip(text, MESSAGE_LIMIT)}" if text.strip() else None
    if item_type == "mcp_tool_call":
        status = item.get("status") or "?"
        line = f"🔧 {item.get('tool') or '(unknown tool)'}({_args(item.get('arguments'))})"
        if status != "completed":
            line += f" ✗ {status}"
            detail = _failure_detail(item)
            if detail:
                line += f": {detail}"
        return line
    if item_type == "web_search":
        action = item.get("action") or {}
        if action.get("type") == "open_page" and action.get("url"):
            return f"🌐 open {_clip(action['url'], COMMAND_LIMIT)}"
        query = item.get("query") or action.get("query")
        return f"🔎 {_clip(query, COMMAND_LIMIT)}" if query else None
    if item_type == "command_execution":
        command = item.get("command")
        if isinstance(command, list):
            command = " ".join(str(part) for part in command)
        if not command:
            return None
        exit_code = item.get("exit_code")
        suffix = f" (exit {exit_code})" if exit_code not in (None, 0) else ""
        return f"$ {_clip(command, COMMAND_LIMIT)}{suffix}"
    return None


class Follower:
    """Prints what each running session's agent does, prefixed with the session id."""

    def __init__(self, emit):
        self._emit = emit
        self._tails: dict[str, EventTail] = {}

    def flush(self, session_id: str, events_path: Path) -> None:
        tail = self._tails.get(session_id)
        if tail is None:
            tail = self._tails[session_id] = EventTail(events_path)
        for event in tail.read_new():
            try:
                line = describe(event)
            except Exception:  # an event shape this version does not know: never stop the run
                continue
            if line:
                self._emit(f"{session_id:<{PREFIX_WIDTH}}  {line}")

    def forget(self, session_id: str) -> None:
        self._tails.pop(session_id, None)
