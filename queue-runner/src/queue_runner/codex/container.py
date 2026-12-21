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
        # The shared config.toml is writable by a session, so no session reads it: every setting
        # arrives as an override below instead.
        "--ephemeral", "--ignore-rules", "--ignore-user-config", "--no-subagents",
        "-m", cfg.model,
        *[arg for item in codex_overrides(cfg) for arg in ("-c", item)],
        "--output-schema", f"/work/{SCHEMA_NAME}",
        "-o", f"/work/{REPORT_NAME}",
        spec.queue.prompt,
    ]  # fmt: skip


def session_env(spec: SessionSpec) -> dict[str, str]:
    """The environment for the docker subprocess; docker reads the token from here."""
    return {**os.environ, TOKEN_ENV: spec.token}


def _mcp_url(cfg: Config) -> str:
    return cfg.site_url.rstrip("/") + "/api/mcp/admin"


def codex_overrides(cfg: Config) -> list[str]:
    """Every setting a session needs, as `key=value` for `codex exec -c`; each is valid TOML.

    `-c` is marked deprecated in Codex 0.179.0 (it prefers config.toml) but works on the pinned
    version. Re-check it when the pin moves: this is the one place the settings are listed.
    """
    return [
        f"model_reasoning_effort={json.dumps(cfg.reasoning_effort)}",
        "features.multi_agent_v2=false",
        "agents.enabled=false",
        "check_for_update_on_startup=false",
        # State Codex could carry from one session into the next through the shared home.
        "features.memories=false",
        "features.hooks=false",
        "features.plugins=false",
        f"mcp_servers.admin.url={json.dumps(_mcp_url(cfg))}",
        f'mcp_servers.admin.bearer_token_env_var="{TOKEN_ENV}"',
        # exec has no one to approve a tool call; without this destructive tools are cancelled
        'mcp_servers.admin.default_tools_approval_mode="approve"',
    ]


# Top-level names in the Codex home that Codex 0.179.0 loads into a session (instructions,
# skills, prompts, plugins, hooks, rules); a session must never leave one behind. Checked against
# 0.179.0 only: re-check this list whenever the pinned Codex version changes. Anything starting
# with "memor" (the memories feature) is watched as well.
WATCHED_NAMES = frozenset(
    {"AGENTS.md", "AGENTS.override.md", "skills", "prompts", "plugins", "hooks", "rules"}
)
WATCHED_PREFIX = "memor"
CHECK_SEPARATOR = "--"
# Prints the config hash, a separator, then the top-level names. Reads only; no deletion.
CHECK_SCRIPT = (
    "cd /home/agent/.codex && { sha256sum config.toml 2>/dev/null || echo MISSING; "
    f"echo {CHECK_SEPARATOR}; ls -A; }}"
)


def integrity_problems(output: str, expected_hash: str) -> list[str]:
    """What changed in the Codex home, from the check container's output. Raises ValueError."""
    lines = output.splitlines()
    if CHECK_SEPARATOR not in lines:
        raise ValueError(f"unexpected check output: {output[:200]!r}")
    split = lines.index(CHECK_SEPARATOR)
    head, names = lines[:split], lines[split + 1 :]
    if len(head) != 1:
        raise ValueError(f"unexpected check output: {output[:200]!r}")
    problems = []
    if head[0] == "MISSING":
        problems.append("config.toml is missing")
    elif head[0].split()[0] != expected_hash:
        problems.append("config.toml changed")
    watched = [n for n in names if n in WATCHED_NAMES or n.startswith(WATCHED_PREFIX)]
    problems.extend(f"{name} appeared" for name in sorted(watched))
    return problems


def codex_config_toml(cfg: Config) -> str:
    """Written by prepare() for login and the usage reader; sessions ignore it."""
    return (
        f"model_reasoning_effort = {json.dumps(cfg.reasoning_effort)}\n"
        "check_for_update_on_startup = false\n"
        "\n"
        "[features]\n"
        "multi_agent_v2 = false\n"
        "\n"
        "[agents]\n"
        "enabled = false\n"
        "\n"
        "[mcp_servers.admin]\n"
        f"url = {json.dumps(_mcp_url(cfg))}\n"
        f'bearer_token_env_var = "{TOKEN_ENV}"\n'
        # exec has no one to approve a tool call; without this destructive tools are cancelled
        'default_tools_approval_mode = "approve"\n'
    )
