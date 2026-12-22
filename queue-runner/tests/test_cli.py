import subprocess
from pathlib import Path
from unittest.mock import MagicMock, patch

from typer.testing import CliRunner

from queue_runner import cli
from queue_runner.codex.usage import Usage
from queue_runner.runner import RunSummary

BODY = 'site_url = "https://x.test"\ntoken = "tok-secret"\nimage = "qr:1"\n'


def summary(kind="done", run_dir=None):
    return RunSummary([], {}, None, None, "all quiet", kind, run_dir)


def invoke(args, config_file, body=BODY):
    path = config_file(body)
    return CliRunner().invoke(cli.app, [*args, "--config", str(path)])


def test_cli_run_uses_config_overrides(config_file, tmp_path):
    with patch.object(cli, "Runner") as runner, patch.object(cli, "CodexAgent"):
        runner.return_value.run.return_value = summary(run_dir=tmp_path)
        result = invoke(["run", "--watch", "--concurrency", "2", "--threshold", "55"], config_file)
    assert result.exit_code == 0, result.output
    cfg = runner.call_args.args[0]
    assert (cfg.concurrency, cfg.usage_threshold) == (2, 55.0)
    runner.return_value.run.assert_called_once_with(True)
    assert (tmp_path / "summary.txt").read_text().strip()
    assert "tok-secret" not in result.output


def test_cli_run_exit_codes(config_file):
    expected = {
        "done": 0, "all_dropped": 0, "usage_threshold": 0, "interrupted": 0, "all_failed": 1,
        "auth": 1, "agent_error": 1, "usage_limited": 1, "tampered": 1, "check_unavailable": 1,
    }  # fmt: skip
    for kind, code in expected.items():
        with patch.object(cli, "Runner") as runner, patch.object(cli, "CodexAgent"):
            runner.return_value.run.return_value = summary(kind)
            assert invoke(["run"], config_file).exit_code == code, kind


def test_cli_run_rejects_bad_overrides(config_file):
    for args in (["--concurrency", "0"], ["--threshold", "100"], ["--threshold", "0"]):
        with patch.object(cli, "Runner") as runner:
            result = invoke(["run", *args], config_file)
        assert result.exit_code == 2
        assert "Traceback" not in result.output
        runner.assert_not_called()


def test_cli_config_error_is_a_message_not_a_traceback(tmp_path):
    result = CliRunner().invoke(cli.app, ["usage", "--config", str(tmp_path / "missing.toml")])
    assert result.exit_code == 2
    assert "config file not found" in result.output


def test_cli_login_prepares_volume_then_runs_interactively(config_file):
    calls = []

    def fake_run(argv, **kw):
        calls.append((argv, kw))
        return subprocess.CompletedProcess(argv, 0, stdout="Logged in\n", stderr="")

    with patch.object(cli, "CodexAgent") as agent, patch.object(cli.subprocess, "run", fake_run):
        result = invoke(["login"], config_file)
    assert result.exit_code == 0, result.output
    agent.return_value.prepare.assert_called_once()
    argv = calls[0][0]
    assert argv[:4] == ["docker", "run", "--rm", "-it"]
    assert argv[-4:] == ["qr:1", "codex", "login", "--device-auth"] or "--device-auth" in argv
    assert "queue-runner-codex:/home/agent/.codex" in argv
    assert "/dev/null:/home/agent/.codex/AGENTS.md:ro" in argv
    assert any(a.startswith("type=tmpfs,dst=/home/agent/.codex/skills") for a in argv)
    assert "capture_output" not in calls[0][1]
    assert "login" in calls[1][0] and "status" in calls[1][0]
    assert "tok-secret" not in " ".join(map(str, calls))


def test_cli_build_image(config_file):
    with patch.object(cli.subprocess, "run") as run:
        run.return_value = subprocess.CompletedProcess([], 0)
        result = invoke(["build-image"], config_file)
    assert result.exit_code == 0
    argv = run.call_args.args[0]
    assert argv[:4] == ["docker", "build", "-t", "qr:1"]
    assert (Path(argv[-1]) / "Dockerfile").exists()
    assert not any("CODEX_VERSION" in a for a in argv)


def test_cli_usage_prints_percent_and_reset(config_file):
    from datetime import UTC, datetime

    reset = datetime(2026, 12, 22, 14, 0, tzinfo=UTC)
    with patch.object(cli, "CodexAgent") as agent:
        agent.return_value.read_usage.return_value = Usage(34.0, reset, 10080, False)
        result = invoke(["usage"], config_file)
    assert result.exit_code == 0
    assert (
        "Codex weekly 34% used, resets " + reset.astimezone().strftime("%a %H:%M") in result.output
    )


def test_rich_display_constructs():
    from queue_runner.display import RichDisplay

    assert RichDisplay(MagicMock()) is not None


def test_rich_display_renders_state():
    from io import StringIO

    from rich.console import Console

    from fakes import queue
    from queue_runner.display import RichDisplay
    from queue_runner.runner import RunState

    out = StringIO()
    with RichDisplay(Console(file=out, width=100), threshold=80) as display:
        display.update(
            RunState(Path("/r"), [queue("duplicates", 12)], [("1-duplicates", "duplicates")],
                     1, {}, Usage(34.0, None, None, False), 9, 2, 0)
        )  # fmt: skip
        display.message("hello")
    text = out.getvalue()
    assert "12 waiting" in text and "1 running" in text and "Finished 9" in text
    assert "stops at 80%" in text
