"""Read the weekly Codex usage window through `codex app-server` in a short-lived container."""

from __future__ import annotations

import json
import subprocess
from dataclasses import dataclass
from datetime import UTC, datetime

from queue_runner.config import Config

WEEK_MINUTES = 10080
TIMEOUT_S = 60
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
        "-v", f"{cfg.codex_home_volume}:/home/agent/.codex",
        cfg.image,
        "codex", "app-server",
    ]  # fmt: skip


def _requests() -> str:
    messages = [
        {"id": 1, "method": "initialize", "params": {"clientInfo": CLIENT_INFO}},
        {"method": "initialized"},
        {"id": 2, "method": "account/rateLimits/read"},
    ]
    return "".join(json.dumps(m) + "\n" for m in messages)


def _response_with_id(stdout: str, wanted: int) -> dict | None:
    for line in stdout.splitlines():
        try:
            message = json.loads(line)
        except ValueError:
            continue
        if isinstance(message, dict) and message.get("id") == wanted:
            return message
    return None


def read_usage(cfg: Config, run=subprocess.run) -> Usage:
    try:
        done = run(
            usage_argv(cfg),
            input=_requests(),
            capture_output=True,
            text=True,
            timeout=TIMEOUT_S,
        )
    except (OSError, subprocess.SubprocessError) as error:
        raise UsageUnavailable(f"could not run codex app-server: {error}") from error
    stdout = done.stdout if isinstance(done.stdout, str) else ""
    if _response_with_id(stdout, 1) is None:
        raise UsageUnavailable(
            f"codex app-server did not answer initialize (exit {done.returncode})"
        )
    response = _response_with_id(stdout, 2)
    if response is None:
        raise UsageUnavailable(
            f"no rate limits answer from codex app-server (exit {done.returncode})"
        )
    if "error" in response or not isinstance(response.get("result"), dict):
        raise UsageUnavailable(f"rate limits request failed: {response.get('error')!r}")
    return parse_rate_limits(response["result"])
