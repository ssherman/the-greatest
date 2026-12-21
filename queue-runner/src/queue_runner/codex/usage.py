"""Read the weekly Codex usage window through `codex app-server` in a short-lived container."""

from __future__ import annotations

import contextlib
import json
import queue
import subprocess
import threading
import time
from dataclasses import dataclass
from datetime import UTC, datetime

from queue_runner.config import Config

WEEK_MINUTES = 10080
TIMEOUT_S = 60.0
STDERR_TAIL = 400
CLIENT_INFO = {"name": "queue-runner", "version": "0.1.0"}


class UsageUnavailable(Exception):
    """The usage could not be read; the runner treats that as a reason not to start sessions."""


@dataclass(frozen=True)
class Usage:
    used_percent: float
    resets_at: datetime | None
    window_minutes: int | None
    has_credits: bool


def parse_rate_limits(response: dict) -> Usage:
    limits = response.get("rateLimits") if isinstance(response, dict) else None
    if not isinstance(limits, dict):
        raise UsageUnavailable("rate limits response has no rateLimits")
    for key in ("primary", "secondary"):
        window = limits.get(key)
        if not isinstance(window, dict) or window.get("windowDurationMins") != WEEK_MINUTES:
            continue
        used = window.get("usedPercent")
        if isinstance(used, bool) or not isinstance(used, int | float):
            raise UsageUnavailable(f"weekly window has no usable usedPercent: {used!r}")
        resets = window.get("resetsAt")
        resets_at = (
            datetime.fromtimestamp(resets, UTC)
            if isinstance(resets, int | float) and not isinstance(resets, bool)
            else None
        )
        credits = limits.get("credits")
        has_credits = bool(credits.get("hasCredits")) if isinstance(credits, dict) else False
        return Usage(float(used), resets_at, WEEK_MINUTES, has_credits)
    raise UsageUnavailable("no weekly rate limit window in the response")


def usage_argv(cfg: Config) -> list[str]:
    return [
        "docker", "run", "--rm", "-i",
        "--memory", cfg.memory,
        "--memory-swap", cfg.memory,
        "--pids-limit", str(cfg.pids_limit),
        "--label", "queue-runner.usage=1",
        "-v", f"{cfg.codex_home_volume}:/home/agent/.codex",
        cfg.image,
        "codex", "app-server",
    ]  # fmt: skip


def _send(proc, message: dict) -> None:
    proc.stdin.write(json.dumps(message) + "\n")
    proc.stdin.flush()


def _await_response(lines: queue.Queue, wanted: int, deadline: float) -> dict:
    """Read lines until the response with this id; skip noise and server-initiated messages."""
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise UsageUnavailable("timed out waiting for codex app-server")
        try:
            line = lines.get(timeout=remaining)
        except queue.Empty:
            raise UsageUnavailable("timed out waiting for codex app-server") from None
        if line is None:
            raise UsageUnavailable("codex app-server closed its output early")
        try:
            message = json.loads(line)
        except ValueError:
            continue
        if not isinstance(message, dict) or "method" in message or message.get("id") != wanted:
            continue
        if "error" in message or not isinstance(message.get("result"), dict):
            raise UsageUnavailable(
                f"codex app-server request {wanted} failed: {message.get('error')!r}"
            )
        return message["result"]


def _pump(stream, sink) -> None:
    try:
        for line in iter(stream.readline, ""):
            sink(line)
    except (OSError, ValueError):
        pass
    finally:
        sink(None)


def read_usage(cfg: Config, popen=subprocess.Popen, timeout_s: float = TIMEOUT_S) -> Usage:
    try:
        proc = popen(
            usage_argv(cfg),
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
    except (OSError, subprocess.SubprocessError) as error:
        raise UsageUnavailable(f"could not run codex app-server: {error}") from error

    lines: queue.Queue = queue.Queue()
    stderr_lines: list[str] = []
    for stream, sink in ((proc.stdout, lines.put), (proc.stderr, stderr_lines.append)):
        threading.Thread(target=_pump, args=(stream, sink), daemon=True).start()
    deadline = time.monotonic() + timeout_s
    try:
        _send(proc, {"id": 1, "method": "initialize", "params": {"clientInfo": CLIENT_INFO}})
        _await_response(lines, 1, deadline)
        _send(proc, {"method": "initialized"})
        _send(proc, {"id": 2, "method": "account/rateLimits/read"})
        result = _await_response(lines, 2, deadline)
        return parse_rate_limits(result)
    except UsageUnavailable as error:
        tail = "".join(s for s in stderr_lines if s)[-STDERR_TAIL:].strip()
        if tail:
            raise UsageUnavailable(f"{error}; stderr: {tail}") from error
        raise
    except OSError as error:
        raise UsageUnavailable(f"could not talk to codex app-server: {error}") from error
    finally:
        with contextlib.suppress(OSError):
            proc.stdin.close()
        proc.kill()
        with contextlib.suppress(subprocess.SubprocessError):
            proc.wait(timeout=10)
