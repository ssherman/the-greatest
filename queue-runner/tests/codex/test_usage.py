import io
import json
import queue
from datetime import UTC, datetime
from pathlib import Path
from types import SimpleNamespace

import pytest

from queue_runner.codex.usage import UsageUnavailable, parse_rate_limits, read_usage, usage_argv
from queue_runner.config import Config

RATE_LIMITS = json.loads((Path(__file__).parent.parent / "fixtures/rate_limits.json").read_text())


def cfg():
    return Config(site_url="https://x.test", token="t", image="img:1")


def test_parse_rate_limits_weekly_window():
    usage = parse_rate_limits(RATE_LIMITS)

    assert usage.used_percent == 23
    assert usage.resets_at == datetime.fromtimestamp(1798325262, UTC)
    assert usage.window_minutes == 10080
    assert usage.has_credits is False


def test_parse_rate_limits_uses_secondary_when_it_is_weekly():
    limits = {
        "rateLimits": {
            "primary": {"usedPercent": 1, "windowDurationMins": 300, "resetsAt": 1},
            "secondary": {"usedPercent": 40, "windowDurationMins": 10080, "resetsAt": 2},
            "credits": {"hasCredits": True},
        }
    }

    usage = parse_rate_limits(limits)

    assert usage.used_percent == 40
    assert usage.has_credits is True


def test_parse_rate_limits_without_window_raises():
    with pytest.raises(UsageUnavailable):
        parse_rate_limits(
            {"rateLimits": {"primary": {"usedPercent": 1, "windowDurationMins": 300}}}
        )
    with pytest.raises(UsageUnavailable):
        parse_rate_limits({})


def test_usage_argv_is_bounded_and_mounts_only_the_codex_home():
    argv = usage_argv(cfg())

    assert argv == [
        "docker", "run", "--rm", "-i",
        "--memory", "4g", "--memory-swap", "4g", "--pids-limit", "512",
        "--label", "queue-runner.usage=1",
        "-v", "queue-runner-codex:/home/agent/.codex",
        "img:1", "codex", "app-server",
    ]  # fmt: skip


class FakeProc:
    """An app-server stand-in: answers id 2 only once id 1 was read and stdin is still open."""

    def __init__(
        self, *, answer_initialize=True, rate_response=None, noise=(), silent=False, stderr=""
    ):
        self.out = queue.Queue()
        self.stdin_closed = False
        self.read_initialize_reply = False
        self.killed = False
        self.sent = []
        self.answer_initialize = answer_initialize
        self.rate_response = rate_response or {"id": 2, "result": RATE_LIMITS}
        self.noise = noise
        self.silent = silent
        self.stdin = self
        self.stdout = SimpleNamespace(readline=self._readline)
        self.stderr = io.StringIO(stderr)

    # stdin
    def write(self, text):
        for line in text.splitlines():
            message = json.loads(line)
            self.sent.append(message)
            if self.silent:
                continue
            if message.get("method") == "initialize" and self.answer_initialize:
                for n in self.noise:
                    self.out.put(n)
                self.out.put(json.dumps({"id": 1, "result": {}}) + "\n")
            elif message.get("method") == "account/rateLimits/read":
                methods = [m.get("method") for m in self.sent]
                if "initialized" in methods and not self.stdin_closed:
                    self.out.put(json.dumps(self.rate_response) + "\n")

    def flush(self):
        pass

    def close(self):
        self.stdin_closed = True

    # stdout
    def _readline(self):
        return self.out.get()

    def kill(self):
        self.killed = True
        self.out.put("")

    def wait(self, timeout=None):
        return 0


def test_read_usage_exchanges_json_rpc_in_order():
    proc = FakeProc(noise=['{"method": "configWarning", "params": {}}\n', "not json\n"])

    usage = read_usage(cfg(), popen=lambda argv, **kw: proc)

    assert [m.get("method") for m in proc.sent] == [
        "initialize",
        "initialized",
        "account/rateLimits/read",
    ]
    assert proc.sent[0]["params"]["clientInfo"]["name"] == "queue-runner"
    assert "id" not in proc.sent[1]
    assert usage.used_percent == 23
    assert proc.killed and proc.stdin_closed


def test_read_usage_times_out_on_a_silent_server():
    proc = FakeProc(silent=True)

    with pytest.raises(UsageUnavailable, match="timed out"):
        read_usage(cfg(), popen=lambda argv, **kw: proc, timeout_s=0.2)

    assert proc.killed


def test_read_usage_failures_raise():
    error = {"id": 2, "error": {"message": "not logged in"}}
    with pytest.raises(UsageUnavailable, match="not logged in"):
        read_usage(cfg(), popen=lambda a, **k: FakeProc(rate_response=error))
    with pytest.raises(UsageUnavailable):
        read_usage(cfg(), popen=lambda a, **k: FakeProc(rate_response={"id": 2, "result": {}}))


def test_read_usage_fails_on_an_initialize_error_and_reports_stderr():
    proc = FakeProc(answer_initialize=False, stderr="boom: no such volume\n")
    original = proc.write

    def write(text):
        original(text)
        if '"initialize"' in text:
            proc.out.put(json.dumps({"id": 1, "error": {"message": "bad init"}}) + "\n")

    proc.write = write

    with pytest.raises(UsageUnavailable, match="bad init") as raised:
        read_usage(cfg(), popen=lambda a, **k: proc)

    assert "boom: no such volume" in str(raised.value)


def test_read_usage_missing_docker_raises():
    def missing(argv, **kw):
        raise FileNotFoundError("docker")

    with pytest.raises(UsageUnavailable):
        read_usage(cfg(), popen=missing)
