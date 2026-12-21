import json
import subprocess
from datetime import UTC, datetime
from pathlib import Path
from types import SimpleNamespace

import pytest

from queue_runner.codex.usage import UsageUnavailable, parse_rate_limits, read_usage, usage_argv
from queue_runner.config import Config

RATE_LIMITS = json.loads((Path(__file__).parent.parent / "fixtures/rate_limits.json").read_text())


def cfg():
    return Config(site_url="https://x.test", token="t", image="img:1")


def reply(*messages):
    return SimpleNamespace(stdout="".join(json.dumps(m) + "\n" for m in messages), returncode=0)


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


def test_usage_argv_mounts_only_the_codex_home():
    argv = usage_argv(cfg())

    assert argv == [
        "docker", "run", "--rm", "-i",
        "-v", "queue-runner-codex:/home/agent/.codex",
        "img:1", "codex", "app-server",
    ]  # fmt: skip


def test_read_usage_speaks_json_rpc():
    seen = {}

    def fake_run(argv, **kwargs):
        seen["argv"], seen["input"], seen["timeout"] = argv, kwargs["input"], kwargs["timeout"]
        return reply({"id": 1, "result": {}}, {"id": 2, "result": RATE_LIMITS})

    usage = read_usage(cfg(), run=fake_run)

    sent = [json.loads(line) for line in seen["input"].splitlines()]
    assert [m["method"] for m in sent] == ["initialize", "initialized", "account/rateLimits/read"]
    assert sent[0]["params"]["clientInfo"]["name"] == "queue-runner"
    assert "id" not in sent[1]
    assert seen["timeout"] > 0
    assert usage.used_percent == 23


@pytest.mark.parametrize(
    "outcome",
    [
        reply({"id": 1, "result": {}}, {"id": 2, "error": {"message": "not logged in"}}),
        reply({"id": 1, "result": {}}),
        reply(),
    ],
)
def test_read_usage_failures_raise(outcome):
    with pytest.raises(UsageUnavailable):
        read_usage(cfg(), run=lambda argv, **kw: outcome)


def test_read_usage_timeout_and_missing_docker_raise():
    def timeout(argv, **kw):
        raise subprocess.TimeoutExpired(argv, 60)

    def missing(argv, **kw):
        raise FileNotFoundError("docker")

    for run in (timeout, missing):
        with pytest.raises(UsageUnavailable):
            read_usage(cfg(), run=run)
