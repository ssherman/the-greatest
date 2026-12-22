import io
import json
import threading
from datetime import UTC, datetime
from pathlib import Path
from types import SimpleNamespace

import pytest

from queue_runner.codex.container import placeholder_mounts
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
    argv = usage_argv(cfg(), "usage-1")

    assert argv == [
        "docker", "run", "--rm", "-i",
        "--memory", "4g", "--memory-swap", "4g", "--pids-limit", "512",
        "--name", "usage-1",
        "--label", "queue-runner.usage=1",
        "-v", "queue-runner-codex:/home/agent/.codex",
        *placeholder_mounts(),
        "img:1", "codex", "app-server",
    ]  # fmt: skip


class FakeProc:
    """An app-server stand-in that answers lazily, on the read side.

    The id 1 reply is handed out only through readline, and id 2 is produced only if the id 1
    reply had already been read when rateLimits/read was written and stdin is still open when
    id 2 would be read. A client that batches its writes or closes stdin early never gets id 2.
    """

    def __init__(self, *, rate_response=None, init_response=None, noise=(), silent=False,
                 stderr=""):  # fmt: skip
        self.cond = threading.Condition()
        self.stdin_closed = False
        self.killed = False
        self.sent = []
        self.init_requested = False
        self.id1_handed = False
        self.id2_allowed = False
        self.id2_handed = False
        self.noise = list(noise)
        self.init_response = init_response or {"id": 1, "result": {}}
        self.rate_response = rate_response or {"id": 2, "result": RATE_LIMITS}
        self.silent = silent
        self.stdin = self
        self.stdout = SimpleNamespace(readline=self._readline, close=lambda: None)
        self.stderr = io.StringIO(stderr)

    # stdin
    def write(self, text):
        with self.cond:
            for line in text.splitlines():
                message = json.loads(line)
                self.sent.append(message)
                method = message.get("method")
                if method == "initialize":
                    self.init_requested = True
                elif method == "account/rateLimits/read":
                    methods = [m.get("method") for m in self.sent]
                    self.id2_allowed = self.id1_handed and "initialized" in methods
            self.cond.notify_all()

    def flush(self):
        pass

    def close(self):
        with self.cond:
            self.stdin_closed = True
            self.cond.notify_all()

    # stdout
    def _readline(self):
        with self.cond:
            while True:
                if self.killed:
                    return ""
                if self.silent:
                    self.cond.wait(timeout=0.05)
                    continue
                if self.noise and self.init_requested:
                    return self.noise.pop(0)
                if self.init_requested and not self.id1_handed:
                    self.id1_handed = True
                    return json.dumps(self.init_response) + "\n"
                if self.id2_allowed and not self.id2_handed and not self.stdin_closed:
                    self.id2_handed = True
                    return json.dumps(self.rate_response) + "\n"
                self.cond.wait(timeout=0.05)

    def kill(self):
        with self.cond:
            self.killed = True
            self.cond.notify_all()

    def wait(self, timeout=None):
        return 0


def read(proc, **kw):
    kw.setdefault("timeout_s", 3)
    return read_usage(cfg(), popen=lambda argv, **k: proc, cleanup=lambda *a, **k: None, **kw)


def test_read_usage_exchanges_json_rpc_in_order():
    proc = FakeProc(noise=['{"method": "configWarning", "params": {}}\n', "not json\n"])

    usage = read(proc)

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
        read(proc, timeout_s=0.2)

    assert proc.killed


def test_read_usage_failures_raise():
    error = {"id": 2, "error": {"message": "not logged in"}}
    with pytest.raises(UsageUnavailable, match="not logged in"):
        read(FakeProc(rate_response=error))
    with pytest.raises(UsageUnavailable):
        read(FakeProc(rate_response={"id": 2, "result": {}}))


def test_read_usage_fails_on_an_initialize_error_and_reports_stderr():
    proc = FakeProc(
        init_response={"id": 1, "error": {"message": "bad init"}},
        stderr="boom: no such volume\n",
    )

    with pytest.raises(UsageUnavailable, match="bad init") as raised:
        read(proc)

    assert "boom: no such volume" in str(raised.value)


def test_read_usage_broken_pipe_includes_stderr():
    proc = FakeProc(stderr="docker: no such image\n")

    def broken(text):
        raise BrokenPipeError("gone")

    proc.write = broken

    with pytest.raises(UsageUnavailable, match="no such image"):
        read(proc)


def test_read_usage_removes_the_named_container():
    calls = []
    proc = FakeProc()
    argvs = []

    def popen(argv, **kw):
        argvs.append(argv)
        return proc

    read_usage(cfg(), popen=popen, timeout_s=3, cleanup=lambda argv, **kw: calls.append(argv))

    name = argvs[0][argvs[0].index("--name") + 1]
    assert name.startswith("queue-runner-usage-")
    assert calls == [["docker", "rm", "-f", name]]


def test_read_usage_missing_docker_raises():
    def missing(argv, **kw):
        raise FileNotFoundError("docker")

    with pytest.raises(UsageUnavailable):
        read_usage(cfg(), popen=missing)
