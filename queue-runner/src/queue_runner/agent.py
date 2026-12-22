"""The agent the runner drives: Codex in a container, behind a small protocol the tests fake."""

from __future__ import annotations

import contextlib
import hashlib
import subprocess
import time
import uuid
from dataclasses import replace
from pathlib import Path
from typing import Protocol

from queue_runner.codex.container import (
    CHECK_SCRIPT,
    SessionSpec,
    codex_config_toml,
    integrity_problems,
    prepare_scratch,
    report_path,
    session_argv,
    session_env,
)
from queue_runner.codex.events import SessionOutcome, parse_session
from queue_runner.codex.usage import Usage, read_usage
from queue_runner.config import Config

DEADLINE_MARGIN_MINUTES = 10
PREPARE_TIMEOUT_S = 120
CHECK_TIMEOUT_S = 60
STDERR_TAIL = 400
# Everything in the shared volume except the login (and its lock files) is dropped, so nothing a
# session wrote (AGENTS.md, skills, rules, history) reaches a later one. Never touches auth.json.
RESET_AND_WRITE_CONFIG = (
    "set -e; cd /home/agent/.codex; "
    "find . -mindepth 1 -maxdepth 1 ! -name auth.json ! -name 'auth*.lock' -exec rm -rf {} +; "
    "cat > config.toml"
)


class AgentError(Exception):
    """The agent could not be prepared or a session could not be launched."""


class CheckUnavailable(Exception):
    """The integrity check container could not run (docker failed to start or exited non-zero)."""


class RunningSession(Protocol):
    session_id: str
    queue_key: str

    def poll(self) -> SessionOutcome | None: ...

    def stop(self) -> None: ...


class Agent(Protocol):
    def prepare(self) -> None: ...

    def start(self, spec: SessionSpec) -> RunningSession: ...

    def read_usage(self) -> Usage: ...

    def check(self) -> list[str]:
        """What changed in the Codex home since prepare(); raises CheckUnavailable."""
        ...


class CodexSession:
    def __init__(self, agent: CodexAgent, spec: SessionSpec, proc, files, deadline: float):
        self.session_id = spec.session_id
        self.queue_key = spec.queue.key
        self._agent = agent
        self._spec = spec
        self._proc = proc
        self._files = files
        self._deadline = deadline
        self._events = spec.run_dir / f"{spec.session_id}.jsonl"

    def poll(self) -> SessionOutcome | None:
        code = self._proc.poll()
        if code is not None:
            self._close()
            outcome = parse_session(self._events, report_path(self._spec))
            if code != 0 and not outcome.failed:
                outcome = replace(
                    outcome, failed=True, error=f"container exited with status {code}"
                )
            return self._with_stderr(outcome)
        if self._agent._monotonic() < self._deadline:
            return None
        self.stop()
        outcome = parse_session(self._events, report_path(self._spec))
        minutes = round((self._deadline - self._started_at) / 60)
        timed_out = replace(outcome, failed=True, error=f"timed out after {minutes} minutes")
        return self._with_stderr(timed_out)

    def _with_stderr(self, outcome: SessionOutcome) -> SessionOutcome:
        if not outcome.failed:
            return outcome
        try:
            data = (self._events.with_suffix(".stderr")).read_bytes()[-STDERR_TAIL:]
        except OSError:
            return outcome
        tail = data.decode(errors="replace").strip()
        if not tail:
            return outcome
        return replace(outcome, error=f"{outcome.error}; stderr: {tail}")

    def stop(self) -> None:
        with contextlib.suppress(OSError):
            self._proc.kill()
        with contextlib.suppress(OSError, subprocess.SubprocessError):
            self._proc.wait(timeout=10)
        self._agent._remove_containers(self._spec)
        self._close()

    def _close(self) -> None:
        for handle in self._files:
            with contextlib.suppress(OSError):
                handle.close()

    @property
    def _started_at(self) -> float:
        return self._deadline - self._agent.deadline_seconds(self._spec)


class CodexAgent:
    def __init__(
        self,
        cfg: Config,
        popen=subprocess.Popen,
        run=subprocess.run,
        monotonic=time.monotonic,
    ):
        self._cfg = cfg
        self._popen = popen
        self._run = run
        self._monotonic = monotonic
        self._expected_hash: str | None = None

    def prepare(self) -> None:
        """Reset the Codex-home volume to the login plus a fresh config."""
        argv = [
            "docker", "run", "--rm", "-i",
            "-v", f"{self._cfg.codex_home_volume}:/home/agent/.codex",
            self._cfg.image,
            "sh", "-c", RESET_AND_WRITE_CONFIG,
        ]  # fmt: skip
        config = codex_config_toml(self._cfg)
        try:
            result = self._run(
                argv,
                input=config,
                capture_output=True,
                text=True,
                timeout=PREPARE_TIMEOUT_S,
            )
        except (OSError, subprocess.SubprocessError) as error:
            raise AgentError(f"could not write the Codex config: {error}") from error
        if result.returncode != 0:
            tail = (result.stderr or "").strip()[-STDERR_TAIL:]
            raise AgentError(f"could not write the Codex config: {tail}")
        self._expected_hash = hashlib.sha256(config.encode()).hexdigest()

    def check(self) -> list[str]:
        """Compare the shared Codex home with what prepare() wrote, in a tokenless container."""
        if self._expected_hash is None:
            raise CheckUnavailable("the Codex home has not been prepared")
        argv = [
            "docker", "run", "--rm", "--network", "none",
            "--name", f"queue-runner-check-{uuid.uuid4().hex[:12]}",
            "-v", f"{self._cfg.codex_home_volume}:/home/agent/.codex:ro",
            self._cfg.image,
            "sh", "-c", CHECK_SCRIPT,
        ]  # fmt: skip
        try:
            result = self._run(argv, capture_output=True, text=True, timeout=CHECK_TIMEOUT_S)
        except (OSError, subprocess.SubprocessError) as error:
            raise CheckUnavailable(f"could not run the integrity check: {error}") from error
        if result.returncode != 0:
            tail = (result.stderr or "").strip()[-STDERR_TAIL:]
            raise CheckUnavailable(f"the integrity check failed: {tail}")
        try:
            return integrity_problems(result.stdout or "", self._expected_hash)
        except ValueError as error:  # an unreadable listing is treated as a change
            return [f"Codex home could not be listed: {error}"]

    def start(self, spec: SessionSpec) -> CodexSession:
        files = []
        try:
            prepare_scratch(spec)
            events = open(Path(spec.run_dir) / f"{spec.session_id}.jsonl", "wb")  # noqa: SIM115
            files.append(events)
            stderr = open(Path(spec.run_dir) / f"{spec.session_id}.stderr", "wb")  # noqa: SIM115
            files.append(stderr)
            proc = self._popen(
                session_argv(self._cfg, spec),
                env=session_env(spec),
                stdin=subprocess.DEVNULL,
                stdout=events,
                stderr=stderr,
            )
        except (OSError, subprocess.SubprocessError) as error:
            for handle in files:
                handle.close()
            raise AgentError(f"could not start {spec.session_id}: {error}") from error
        return CodexSession(
            self, spec, proc, files, self._monotonic() + self.deadline_seconds(spec)
        )

    def read_usage(self) -> Usage:
        return read_usage(self._cfg)

    def deadline_seconds(self, spec: SessionSpec) -> float:
        claims = self._cfg.claims.get(spec.queue.key, self._cfg.default_claims)
        return (spec.queue.lease_minutes * claims + DEADLINE_MARGIN_MINUTES) * 60

    def _remove_containers(self, spec: SessionSpec) -> None:
        """Killing the docker CLI does not stop its container; remove it by label.

        The run folder name is part of the filter so a leftover from an earlier run with the same
        session id is never matched.
        """
        with contextlib.suppress(OSError, subprocess.SubprocessError):
            listed = self._run(
                [
                    "docker",
                    "ps",
                    "-aq",
                    "--filter",
                    f"label=queue-runner.session={spec.session_id}",
                    "--filter",
                    f"label=queue-runner.run={spec.run_dir.name}",
                ],  # fmt: skip
                capture_output=True,
                text=True,
                timeout=30,
            )
            ids = (listed.stdout or "").split()
            if ids:
                self._run(["docker", "rm", "-f", *ids], capture_output=True, timeout=30)
