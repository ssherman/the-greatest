"""The docker command for one Codex session, and the Codex config it runs with."""

from __future__ import annotations

import json
import os
import re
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


def events_path(spec: SessionSpec) -> Path:
    """The session's `codex exec --json` event log, one event per line."""
    return spec.run_dir / f"{spec.session_id}.jsonl"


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
        "-v", f"{cfg.codex_home_volume}:{CODEX_HOME}",
        *placeholder_mounts(),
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
        "features.apps=false",  # its caches under the Codex home carry model-visible text
        f"mcp_servers.admin.url={json.dumps(_mcp_url(cfg))}",
        f'mcp_servers.admin.bearer_token_env_var="{TOKEN_ENV}"',
        # exec has no one to approve a tool call; without this destructive tools are cancelled
        'mcp_servers.admin.default_tools_approval_mode="approve"',
    ]


CODEX_HOME = "/home/agent/.codex"
# Top-level names in the Codex home that Codex 0.179.0 loads into a session (instructions,
# skills, prompts, plugins, hooks, rules, memories). Sessions get read-only empty mounts over
# them (placeholder_mounts), and the check fails on any that holds content. Checked against
# 0.179.0 only: re-check this list, and the files below, whenever the pinned Codex version
# changes. Names starting with "memor" (any case) are watched as well.
PLACEHOLDER_FILES = ("AGENTS.md", "AGENTS.override.md")
PLACEHOLDER_DIRS = ("skills", "prompts", "rules", "hooks", "plugins", "memories")
WATCHED_NAMES = frozenset(PLACEHOLDER_FILES + PLACEHOLDER_DIRS)
WATCHED_PREFIX = "memor"
# Files every session writes legitimately that carry model-visible text, so a presence check
# cannot police them: the model catalog cache (mounted over with /dev/null, so the server's
# fresh catalog is still fetched but nothing persists) and the apps feature's caches
# (cache/codex_apps_tools, codex-apps-tools-cache.json, codex-app-directory-cache.json; the
# feature is turned off). The first attended run must confirm the model still resolves with
# models_cache.json unreadable.
MODELS_CACHE = f"{CODEX_HOME}/models_cache.json"
# Prints the config hash line, then NUL-separated records: "E name type size" for each top-level
# entry, "P ./dir" for each directory with children, and a final "OK" only if both listings
# succeeded. NULs keep any file name unambiguous. Reads only. It always exits 0, so a failed
# listing shows as a missing "OK" (tampering), not as a failed container (unavailable).
CHECK_SCRIPT = (
    f"cd {CODEX_HOME} && {{ sha256sum config.toml 2>/dev/null || echo MISSING; "
    "( find . -mindepth 1 -maxdepth 1 -printf 'E\\0%P\\0%y\\0%s\\0' && "
    "find . -mindepth 2 -maxdepth 2 -printf 'P\\0%h\\0' && printf 'OK\\0' ) 2>/dev/null; "
    "}; exit 0"
)
# Codex's own state store for the memories feature, written even with the feature off. Matched
# exactly and case-sensitively; any other name starting "memor" is still watched.
CODEX_STATE_FILE = re.compile(r"memories_[0-9]+\.sqlite(-wal|-shm)?")


class ListingError(ValueError):
    """The check's output was not a complete listing of the Codex home."""


def placeholder_mounts() -> list[str]:
    """Read-only empty mounts over the watched names, so a session cannot plant them."""
    args: list[str] = []
    for name in PLACEHOLDER_FILES:
        args += ["-v", f"/dev/null:{CODEX_HOME}/{name}:ro"]
    for name in PLACEHOLDER_DIRS:
        args += ["--mount", f"type=tmpfs,dst={CODEX_HOME}/{name},tmpfs-size=1k,readonly"]
    args += ["-v", f"/dev/null:{MODELS_CACHE}:ro"]
    return args


def _is_watched(name: str) -> bool:
    if CODEX_STATE_FILE.fullmatch(name):
        return False
    lowered = name.lower()
    return lowered in {n.lower() for n in WATCHED_NAMES} or lowered.startswith(WATCHED_PREFIX)


def integrity_problems(output: str, expected_hash: str) -> list[str]:
    """What changed in the Codex home, from the check container's output. Raises ListingError.

    A watched name is fine when it is an empty directory, an empty file or a device (the shapes
    a placeholder mount can leave behind); anything with content, or a link, is a problem.
    """
    head, newline, rest = output.partition("\n")
    tokens = rest.split("\0")
    if not newline or not head.strip() or tokens[-1] != "" or "OK" not in tokens[-2:-1]:
        raise ListingError(f"incomplete listing: {output[:200]!r}")
    tokens = tokens[:-2]
    entries: list[tuple[str, str, int]] = []
    with_children: set[str] = set()
    i = 0
    while i < len(tokens):
        if tokens[i] == "E" and i + 3 < len(tokens) and tokens[i + 3].isdigit():
            entries.append((tokens[i + 1], tokens[i + 2], int(tokens[i + 3])))
            i += 4
        elif tokens[i] == "P" and i + 1 < len(tokens):
            with_children.add(tokens[i + 1].removeprefix("./"))
            i += 2
        else:
            raise ListingError(f"unreadable listing near {tokens[i : i + 4]!r}")
    problems = []
    if head == "MISSING":
        problems.append("config.toml is missing")
    elif head.split()[0] != expected_hash:
        problems.append("config.toml changed")
    bad = []
    for name, kind, size in entries:
        if not _is_watched(name):
            continue
        empty = (
            (kind == "d" and name not in with_children)
            or (kind == "f" and size == 0)
            or kind == "c"
        )
        if not empty:
            bad.append(name)
    problems.extend(f"{name} appeared" for name in sorted(bad))
    return problems


def codex_config_toml(cfg: Config) -> str:
    """Written by prepare() for login and the usage reader; sessions ignore it."""
    return (
        f"model_reasoning_effort = {json.dumps(cfg.reasoning_effort)}\n"
        "check_for_update_on_startup = false\n"
        "\n"
        "[features]\n"
        "multi_agent_v2 = false\n"
        "memories = false\n"
        "hooks = false\n"
        "plugins = false\n"
        "apps = false\n"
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
