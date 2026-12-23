"""The `queue-runner` command line."""

from __future__ import annotations

import json
import subprocess
from dataclasses import replace
from datetime import date, datetime
from pathlib import Path

import typer

from queue_runner.agent import AgentError, CodexAgent
from queue_runner.codex.container import placeholder_mounts
from queue_runner.codex.usage import UsageUnavailable
from queue_runner.config import Config, ConfigError, load_config
from queue_runner.display import RichDisplay
from queue_runner.findings import extract_findings
from queue_runner.follow import Follower
from queue_runner.runner import Runner
from queue_runner.site import SiteClient
from queue_runner.summary import format_summary, local_time

DEFAULT_CONFIG = Path("~/.config/queue-runner/config.toml")
DOCKER_DIR = Path(__file__).resolve().parents[2] / "docker"
# all_failed (queues dropped for repeated failures) is deliberately not here: it exits 1
OK_STOPS = {"done", "all_dropped", "usage_threshold", "interrupted"}
CONFIG_OPTION = typer.Option(DEFAULT_CONFIG, "--config", help="Path to the config file.")

app = typer.Typer(add_completion=False, no_args_is_help=True)


def _load(path: Path) -> Config:
    try:
        return load_config(path.expanduser())
    except ConfigError as error:
        typer.echo(str(error), err=True)
        raise typer.Exit(2) from error


def _fail(message: str, code: int = 1) -> typer.Exit:
    typer.echo(message, err=True)
    return typer.Exit(code)


@app.command()
def run(
    watch: bool = typer.Option(False, "--watch", help="Keep checking for new work."),
    concurrency: int | None = typer.Option(None, "--concurrency", help="Sessions at once."),
    threshold: float | None = typer.Option(None, "--threshold", help="Stop at this weekly %."),
    follow: bool = typer.Option(
        False, "--follow", help="Print what each session's agent says and does, as it happens."
    ),
    config: Path = CONFIG_OPTION,
) -> None:
    """Work the queues until they are empty, usage hits the threshold, or you press Ctrl-C."""
    cfg = _load(config)
    if concurrency is not None:
        if concurrency <= 0:
            raise _fail("--concurrency must be a positive number", 2)
        cfg = replace(cfg, concurrency=concurrency)
    if threshold is not None:
        if not 0 < threshold < 100:
            raise _fail("--threshold must be above 0 and below 100", 2)
        cfg = replace(cfg, usage_threshold=float(threshold))
    with RichDisplay(threshold=cfg.usage_threshold) as display:
        follower = Follower(display.message) if follow else None
        runner = Runner(
            cfg, SiteClient(cfg.site_url, cfg.token), CodexAgent(cfg), display, follower=follower
        )
        summary = runner.run(watch)
    text = format_summary(summary)
    typer.echo(text)
    if summary.run_dir is not None:
        try:
            (summary.run_dir / "summary.txt").write_text(text)
        except OSError as error:
            typer.echo(f"could not write summary.txt: {error}", err=True)
    if summary.stop_kind not in OK_STOPS:
        raise typer.Exit(1)


def _volume_argv(cfg: Config, *args: str, interactive: bool = False) -> list[str]:
    flags = ["-it"] if interactive else []
    return [
        "docker", "run", "--rm", *flags,
        "-v", f"{cfg.codex_home_volume}:/home/agent/.codex",
        *placeholder_mounts(),
        cfg.image, *args,
    ]  # fmt: skip


@app.command()
def login(config: Path = CONFIG_OPTION) -> None:
    """Sign Codex in (device code) and keep the credentials in the Codex home volume."""
    cfg = _load(config)
    try:
        CodexAgent(cfg).prepare()
    except AgentError as error:
        raise _fail(str(error)) from error
    try:
        subprocess.run(_volume_argv(cfg, "codex", "login", "--device-auth", interactive=True))
        status = subprocess.run(
            _volume_argv(cfg, "codex", "login", "status"), capture_output=True, text=True
        )
    except OSError as error:
        raise _fail(f"could not run docker: {error}") from error
    typer.echo((status.stdout or status.stderr or "").strip())
    if status.returncode != 0:
        raise typer.Exit(1)


@app.command("build-image")
def build_image(config: Path = CONFIG_OPTION) -> None:
    """Build the session image from queue-runner/docker."""
    cfg = _load(config)
    try:
        result = subprocess.run(["docker", "build", "-t", cfg.image, str(DOCKER_DIR)])
    except OSError as error:
        raise _fail(f"could not run docker: {error}") from error
    if result.returncode != 0:
        raise typer.Exit(1)


@app.command()
def usage(config: Path = CONFIG_OPTION) -> None:
    """Print the weekly Codex usage and when it resets."""
    cfg = _load(config)
    try:
        reading = CodexAgent(cfg).read_usage()
    except UsageUnavailable as error:
        raise _fail(f"cannot read usage: {error}") from error
    line = f"Codex weekly {reading.used_percent:.0f}% used"
    if reading.resets_at:
        line += f", resets {local_time(reading.resets_at)}"
    typer.echo(line)


@app.command("findings-from-sessions")
def findings_from_sessions(
    since: datetime | None = typer.Option(
        None, "--since", formats=["%Y-%m-%d"], help="Only sessions on or after YYYY-MM-DD."
    ),
    sessions_dir: Path = typer.Option(
        Path("~/.codex/sessions"), "--sessions-dir", help="Where Codex keeps its session files."
    ),
) -> None:
    """Print, as JSON lines, the final reports of sessions that list catalogue problems."""
    directory = sessions_dir.expanduser()
    if not directory.is_dir():
        raise _fail(f"no sessions folder at {directory}", 2)
    since_day: date | None = since.date() if since else None
    for finding in extract_findings(directory, since_day):
        typer.echo(json.dumps(finding))
