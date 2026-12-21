"""The run loop: keep sessions going while there is work, quota and a working site."""

from __future__ import annotations

import time
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path
from typing import Protocol

from queue_runner.agent import Agent, AgentError, RunningSession
from queue_runner.codex.container import SessionSpec
from queue_runner.codex.events import SessionOutcome
from queue_runner.codex.usage import Usage, UsageUnavailable
from queue_runner.config import Config
from queue_runner.scheduler import next_launches
from queue_runner.site import QueueInfo, SiteAuthError, SiteError, SiteUnavailable

POLL_INTERVAL_S = 5
SITE_RETRY_DELAYS_S = (30, 60, 120)
MAX_USAGE_FAILURES = 3
MAX_QUEUE_FAILURES = 2
MAX_ZERO_CLAIMS = 2


@dataclass
class RunSummary:
    sessions: list[tuple[SessionSpec, SessionOutcome]]
    dropped: dict[str, str]
    usage_start: Usage | None
    usage_end: Usage | None
    stop_reason: str


@dataclass(frozen=True)
class RunState:
    run_dir: Path
    queues: list[QueueInfo]
    running: list[tuple[str, str]]  # (session_id, queue_key)
    completed: int
    dropped: dict[str, str]
    usage: Usage | None


class Display(Protocol):
    def update(self, state: RunState) -> None: ...

    def message(self, text: str) -> None: ...


class NullDisplay:
    def update(self, state: RunState) -> None:
        pass

    def message(self, text: str) -> None:
        pass


@dataclass
class _Round:
    """What one launch attempt found."""

    status: str  # launched | idle | blocked | retry | stopped
    detail: str = ""


@dataclass
class _Pass:
    run_dropped: dict[str, str] = field(default_factory=dict)
    pass_dropped: dict[str, str] = field(default_factory=dict)
    failures: dict[str, int] = field(default_factory=dict)
    zero_claims: dict[str, int] = field(default_factory=dict)


class Runner:
    def __init__(
        self,
        cfg: Config,
        site,
        agent: Agent,
        display: Display,
        sleep=time.sleep,
        clock=datetime.now,
    ):
        self._cfg = cfg
        self._site = site
        self._agent = agent
        self._display = display
        self._sleep = sleep
        self._clock = clock

    def run(self, watch: bool) -> RunSummary:
        self._run_dir = self._cfg.run_root / self._clock().strftime("%Y%m%d-%H%M%S")
        self._summary = RunSummary([], {}, None, None, "")
        self._running: dict[str, tuple[SessionSpec, RunningSession]] = {}
        self._counter = 0
        self._memory = _Pass()
        self._queues: list[QueueInfo] = []
        self._usage: Usage | None = None
        self._usage_failures = 0
        self._stop: str | None = None
        try:
            self._run_dir.mkdir(parents=True, exist_ok=True)
            self._agent.prepare()
            self._loop(watch)
        except AgentError as error:
            self._stop = self._stop or f"agent error: {error}"
            self._stop_all()
        except OSError as error:
            self._stop = self._stop or f"cannot use run folder {self._run_dir}: {error}"
        except KeyboardInterrupt:
            self._stop = "interrupted"
            self._stop_all()
        self._summary.stop_reason = self._stop or "finished"
        self._summary.dropped = {**self._memory.run_dropped, **self._memory.pass_dropped}
        self._summary.usage_end = self._final_usage()
        return self._summary

    # -- loop ------------------------------------------------------------------------------

    def _loop(self, watch: bool) -> None:
        changed = True
        while True:
            finished = self._poll()
            changed = changed or finished
            launched = False
            round_ = _Round("idle")
            slots = self._cfg.concurrency - len(self._running)
            if self._stop is None and slots > 0 and (changed or not self._running):
                changed = False
                round_ = self._launch_round(slots)
                launched = round_.status == "launched"
            self._push_state()

            if self._stop is not None:
                if not self._running:
                    return
            elif not self._running and not launched:
                if round_.status == "retry":
                    self._sleep(POLL_INTERVAL_S)
                elif not watch:
                    self._stop = round_.detail or "no work waiting"
                    return
                else:
                    self._display.message(
                        f"{round_.detail or 'no work waiting'}; checking again in "
                        f"{self._cfg.watch_interval_s}s"
                    )
                    self._sleep(self._cfg.watch_interval_s)
                    self._new_pass()
                changed = True
                continue
            if self._running and not finished and not launched:
                self._sleep(POLL_INTERVAL_S)

    def _new_pass(self) -> None:
        self._memory.pass_dropped.clear()
        self._memory.zero_claims.clear()

    # -- launching -------------------------------------------------------------------------

    def _launch_round(self, slots: int) -> _Round:
        usage = self._read_usage()
        if self._stop is not None:
            return _Round("stopped")
        if usage is None:
            return _Round("retry")
        if usage.used_percent >= self._cfg.usage_threshold:
            return _Round(
                "blocked",
                f"usage at {usage.used_percent:.1f}% is at or above the "
                f"{self._cfg.usage_threshold:.1f}% threshold",
            )
        queues = self._fetch_queues()
        if queues is None:
            return _Round("stopped")
        self._queues = queues
        running_by_queue: dict[str, int] = {}
        for _, session in self._running.values():
            running_by_queue[session.queue_key] = running_by_queue.get(session.queue_key, 0) + 1
        dropped = set(self._memory.run_dropped) | set(self._memory.pass_dropped)
        picks = next_launches(queues, running_by_queue, dropped, slots)
        for queue in picks:
            self._counter += 1
            spec = SessionSpec(
                f"{self._counter}-{queue.key}", queue, self._cfg.token, self._run_dir
            )
            session = self._agent.start(spec)
            self._running[spec.session_id] = (spec, session)
            self._display.message(f"started {spec.session_id}")
        return _Round("launched" if picks else "idle")

    def _read_usage(self) -> Usage | None:
        try:
            usage = self._agent.read_usage()
        except UsageUnavailable as error:
            self._usage_failures += 1
            self._display.message(f"cannot read usage ({self._usage_failures}/3): {error}")
            if self._usage_failures >= MAX_USAGE_FAILURES:
                self._stop = f"usage unreadable {self._usage_failures} times in a row: {error}"
            return None
        self._usage_failures = 0
        self._usage = usage
        if self._summary.usage_start is None:
            self._summary.usage_start = usage
        return usage

    def _fetch_queues(self) -> list[QueueInfo] | None:
        delays = [*SITE_RETRY_DELAYS_S, None]
        for delay in delays:
            try:
                return self._site.list_queues(self._cfg.default_claims, self._cfg.claims)
            except SiteAuthError as error:
                self._stop = f"the site rejected the token ({error}); the token needs renewing"
                return None
            except SiteUnavailable as error:
                if delay is None:
                    self._stop = f"site unavailable after retries: {error}"
                    return None
                self._display.message(f"site unavailable ({error}); retrying in {delay}s")
                self._sleep(delay)
            except SiteError as error:
                self._stop = f"site error: {error}"
                return None
        return None

    # -- results ---------------------------------------------------------------------------

    def _poll(self) -> bool:
        finished = False
        for session_id, (spec, session) in list(self._running.items()):
            outcome = session.poll()
            if outcome is None:
                continue
            finished = True
            del self._running[session_id]
            self._summary.sessions.append((spec, outcome))
            self._record(spec.queue.key, outcome)
        return finished

    def _record(self, key: str, outcome: SessionOutcome) -> None:
        memory = self._memory
        if outcome.usage_limited:
            self._stop = self._stop or "Codex usage limit reached"
        if outcome.failed:
            memory.failures[key] = memory.failures.get(key, 0) + 1
            if memory.failures[key] >= MAX_QUEUE_FAILURES and key not in memory.run_dropped:
                memory.run_dropped[key] = f"{MAX_QUEUE_FAILURES} failed sessions in a row"
                self._display.message(f"dropping {key} for this run: failed twice in a row")
            return
        memory.failures[key] = 0
        if outcome.report is None:
            return
        if outcome.report.claimed == 0:
            memory.zero_claims[key] = memory.zero_claims.get(key, 0) + 1
            if memory.zero_claims[key] >= MAX_ZERO_CLAIMS and key not in memory.pass_dropped:
                memory.pass_dropped[key] = f"{MAX_ZERO_CLAIMS} sessions in a row claimed nothing"
                self._display.message(f"dropping {key} for this pass: nothing claimed twice")
        else:
            memory.zero_claims[key] = 0

    def _stop_all(self) -> None:
        for _, session in self._running.values():
            try:
                session.stop()
            except Exception as error:  # noqa: BLE001 - keep stopping the rest
                self._display.message(f"could not stop {session.session_id}: {error}")
        self._running.clear()

    def _final_usage(self) -> Usage | None:
        if self._summary.usage_start is None:
            return None
        try:
            return self._agent.read_usage()
        except (UsageUnavailable, KeyboardInterrupt):
            return None

    def _push_state(self) -> None:
        self._display.update(
            RunState(
                run_dir=self._run_dir,
                queues=self._queues,
                running=[(i, s.queue_key) for i, (_, s) in self._running.items()],
                completed=len(self._summary.sessions),
                dropped={**self._memory.run_dropped, **self._memory.pass_dropped},
                usage=self._usage,
            )
        )
