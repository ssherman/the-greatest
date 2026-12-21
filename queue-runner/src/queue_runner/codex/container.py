"""The docker command for one Codex session, and the Codex config it runs with."""

from __future__ import annotations

import json
import os
import shutil
from dataclasses import dataclass, field
from pathlib import Path

from queue_runner.codex.report_schema import REPORT_SCHEMA_PATH
from queue_runner.config import Config
from queue_runner.site import QueueInfo

TOKEN_ENV = "QUEUE_RUNNER_SITE_TOKEN"
SCHEMA_NAME = "report_schema.json"
REPORT_NAME = "report.json"


@dataclass(frozen=True)
class SessionSpec:
    session_id: str
    queue: QueueInfo
    token: str = field(repr=False)
    run_dir: Path


def scratch_dir(spec: SessionSpec) -> Path:
    return spec.run_dir / f"{spec.session_id}-scratch"


def report_path(spec: SessionSpec) -> Path:
    return scratch_dir(spec) / REPORT_NAME


def prepare_scratch(spec: SessionSpec) -> Path:
    """Create the session's scratch folder writable by the container's uid 10001."""
    path = scratch_dir(spec)
    path.mkdir(parents=True, exist_ok=True)
    path.chmod(0o777)  # mkdir's mode is masked by the umask
    schema = path / SCHEMA_NAME
    shutil.copyfile(REPORT_SCHEMA_PATH, schema)
    schema.chmod(0o444)
    return path


def session_argv(cfg: Config, spec: SessionSpec) -> list[str]:
    return [
        "docker", "run", "--rm",
        "--memory", cfg.memory,
        "--memory-swap", cfg.memory,
        "--cpus", str(cfg.cpus),
        "--pids-limit", str(cfg.pids_limit),
        "--label", f"queue-runner.session={spec.session_id}",
        "--label", f"queue-runner.run={spec.run_dir.name}",
        "-v", f"{cfg.codex_home_volume}:/home/agent/.codex",
        "-v", f"{scratch_dir(spec)}:/work",
        "-e", TOKEN_ENV,  # by name only: the value comes from session_env, never argv
        cfg.image,
        # umask 000: files the container (uid 10001) writes in the scratch folder stay deletable
        # by the host owner. "$@" keeps the prompt out of the shell's parsing.
        "sh", "-c", 'umask 000; exec "$@"', "sh",
        "codex", "exec", "--json", "--skip-git-repo-check",
        "--dangerously-bypass-approvals-and-sandbox",
        "--ephemeral", "--ignore-rules", "--no-subagents",
        "-m", cfg.model,
        "--output-schema", f"/work/{SCHEMA_NAME}",
        "-o", f"/work/{REPORT_NAME}",
        spec.queue.prompt,
    ]  # fmt: skip


def session_env(spec: SessionSpec) -> dict[str, str]:
    """The environment for the docker subprocess; docker reads the token from here."""
    return {**os.environ, TOKEN_ENV: spec.token}


def codex_config_toml(cfg: Config) -> str:
    return (
        f"model_reasoning_effort = {json.dumps(cfg.reasoning_effort)}\n"
        "\n"
        "[features]\n"
        "multi_agent_v2 = false\n"
        "\n"
        "[agents]\n"
        "enabled = false\n"
        "\n"
        "[mcp_servers.admin]\n"
        f"url = {json.dumps(cfg.site_url.rstrip('/') + '/api/mcp/admin')}\n"
        f'bearer_token_env_var = "{TOKEN_ENV}"\n'
        # exec has no one to approve a tool call; without this destructive tools are cancelled
        'default_tools_approval_mode = "approve"\n'
    )
