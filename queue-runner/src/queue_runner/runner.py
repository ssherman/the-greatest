"""The run loop: keep sessions going while there is work, quota and a working site."""

from __future__ import annotations

import time
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path
from typing import Protocol

from queue_runner.agent import Agent, AgentError, CheckUnavailable, RunningSession
from queue_runner.codex.container import SessionSpec, events_path
from queue_runner.codex.events import SessionOutcome
from queue_runner.codex.usage import Usage, UsageUnavailable
from queue_runner.config import Config
from queue_runner.scheduler import next_launches
from queue_runner.site import QueueInfo, SiteAuthError, SiteError, SiteUnavailable

POLL_INTERVAL_S = 5
SITE_RETRY_DELAYS_S = (30, 60, 120)
MAX_USAGE_FAILURES = 3
MAX_CHECK_FAILURES = 3
MAX_QUEUE_FAILURES = 2
MAX_ZERO_CLAIMS = 2
ROUND_INTERVAL_S = 60  # re-check the site this often while slots are free
RECENT_LAUNCH_S = 120  # a session this young may not have claimed its rows yet

# stop_kind values: done, all_dropped, all_failed, usage_threshold, usage_limited, auth,
# site_unavailable, site_error, usage_unavailable, check_unavailable, tampered, agent_error,
# folder_error, interrupted


@dataclass
class RunSummary:
    sessions: list[tuple[SessionSpec, SessionOutcome]]
    dropped: dict[str, str]
    usage_start: Usage | None
    usage_end: Usage | None  # the last usage read, final if it could be read, else the last seen
    stop_reason: str
    stop_kind: str = "done"
    run_dir: Path | None = None


@dataclass(frozen=True)
class RunState:
    run_dir: Path
    queues: list[QueueInfo]
    running: list[tuple[str, str]]  # (session_id, queue_key)
    completed: int
    dropped: dict[str, str]
    usage: Usage | None
    finished: int = 0
    skipped: int = 0
    failed: int = 0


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
    kind: str = "done"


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
        follower=None,
    ):
        self._cfg = cfg
        self._follower = follower
        self._site = site
        self._agent = agent
        self._display = display
        self._sleep = sleep
        self._clock = clock

    def run(self, watch: bool) -> RunSummary:
        self._run_dir = self._cfg.run_root / self._clock().strftime("%Y%m%d-%H%M%S")
        self._summary = RunSummary([], {}, None, None, "", run_dir=self._run_dir)
        self._running: dict[str, tuple[SessionSpec, RunningSession]] = {}
        self._started_at: dict[str, datetime] = {}
        self._last_round: datetime | None = None
        self._counter = 0
        self._memory = _Pass()
        self._queues: list[QueueInfo] = []
        self._usage: Usage | None = None
        self._usage_failures = 0
        self._check_failures = 0
        self._exposed: list[str] = []  # sessions that ran since the last passing check
        self._stop: str | None = None
        self._stop_kind = "done"
        try:
            self._run_dir.mkdir(parents=True, exist_ok=True)
        except OSError as error:
            self._halt("folder_error", f"cannot use run folder {self._run_dir}: {error}")
            return self._finish()
        try:
            try:
                self._agent.prepare()
            except AgentError as error:
                self._halt("agent_error", f"agent could not be prepared: {error}")
            else:
                self._loop(watch)
                self._end_check()
        except KeyboardInterrupt:
            # Unlike every other stop, this kills running sessions, so it always wins the kind.
            earlier = self._stop
            self._stop = "interrupted" if earlier is None else f"interrupted (after: {earlier})"
            self._stop_kind = "interrupted"
            self._stop_all()
            self._append_reason("the final Codex-home check was skipped")
        except BaseException:
            self._stop_all()
            raise
        return self._finish()

    def _finish(self) -> RunSummary:
        self._summary.stop_reason = self._stop or "finished"
        self._summary.stop_kind = self._stop_kind
        self._summary.dropped = {**self._memory.run_dropped, **self._memory.pass_dropped}
        self._summary.usage_end = self._final_usage() or self._usage
        return self._summary

    def _halt(self, kind: str, reason: str) -> None:
        if self._stop is None:
            self._stop = reason
            self._stop_kind = kind

    # -- loop ------------------------------------------------------------------------------

    def _loop(self, watch: bool) -> None:
        changed = True
        while True:
            finished = self._poll()
            changed = changed or finished
            launched = False
            round_ = _Round("idle")
            slots = self._cfg.concurrency - len(self._running)
            now = self._clock()
            due = (
                self._last_round is None
                or (now - self._last_round).total_seconds() >= ROUND_INTERVAL_S
            )
            if self._stop is None and slots > 0 and (changed or due or not self._running):
                changed = False
                self._last_round = now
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
                    self._halt(round_.kind, round_.detail or "no work waiting")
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
                "usage_threshold",
            )
        queues = self._fetch_queues()
        if queues is None:
            return _Round("stopped")
        self._queues = queues
        now = self._clock()
        recent: dict[str, int] = {}
        for session_id, (_, session) in self._running.items():
            if (now - self._started_at[session_id]).total_seconds() < RECENT_LAUNCH_S:
                recent[session.queue_key] = recent.get(session.queue_key, 0) + 1
        dropped = set(self._memory.run_dropped) | set(self._memory.pass_dropped)
        picks = next_launches(
            queues, recent, dropped, slots, self._cfg.default_claims, self._cfg.claims
        )
        launched = False
        for queue in picks:
            if not self._checked():
                if launched:
                    return _Round("launched")
                return _Round("stopped" if self._stop is not None else "retry")
            spec = SessionSpec(
                f"{self._counter + 1}-{queue.key}", queue, self._cfg.token, self._run_dir
            )
            try:
                session = self._agent.start(spec)
            except AgentError as error:
                # Healthy sessions keep running; only launching stops.
                self._halt("agent_error", f"could not start {spec.session_id}: {error}")
                return _Round("launched" if launched else "stopped")
            self._counter += 1
            launched = True
            self._running[spec.session_id] = (spec, session)
            self._started_at[spec.session_id] = now
            self._exposed.append(spec.session_id)
            self._display.message(f"started {spec.session_id}")
        if picks:
            return _Round("launched")
        with_work = {q.key for q in queues if q.waiting > 0}
        if with_work and with_work <= dropped:
            names = ", ".join(sorted(with_work))
            failed = with_work & set(self._memory.run_dropped)
            if failed:
                return _Round(
                    "idle",
                    f"every queue with work was dropped ({names}); failed: "
                    f"{', '.join(sorted(failed))}",
                    "all_failed",
                )
            return _Round("idle", f"every queue with work was dropped ({names})", "all_dropped")
        return _Round("idle")

    def _checked(self) -> bool:
        """True when the Codex home is as prepare() left it and a session may start."""
        try:
            problems = self._agent.check()
        except CheckUnavailable as error:
            self._check_failures += 1
            self._display.message(
                f"cannot check the Codex home ({self._check_failures}/3): {error}"
            )
            if self._check_failures >= MAX_CHECK_FAILURES:
                self._halt(
                    "check_unavailable",
                    f"the Codex home check failed {self._check_failures} times in a row: {error}",
                )
            return False
        self._check_failures = 0
        if problems:
            self._tampered(problems)
            return False
        self._exposed = list(self._running)
        return True

    def _end_check(self) -> None:
        if self._stop_kind in ("tampered", "check_unavailable"):
            return
        try:
            problems = self._agent.check()
        except CheckUnavailable as error:
            self._append_reason(f"the final Codex-home check could not run: {error}")
            return
        if problems:
            self._tampered(problems)

    def _append_reason(self, note: str) -> None:
        self._stop = f"{self._stop or 'finished'}; {note}"

    def _tampered(self, problems: list[str]) -> None:
        """Stop everything and reset the volume; this stop outranks every other reason."""
        sessions = list(dict.fromkeys([*self._exposed, *self._running]))
        self._stop_all()
        reset = ""
        try:
            self._agent.prepare()
        except AgentError as error:
            reset = f"; the reset failed: {error}"
        self._stop = (
            f"the Codex home changed ({', '.join(problems)}); sessions that had run since the "
            f"last passing check: {', '.join(sessions) or 'none'}; the volume was reset{reset}"
        )
        self._stop_kind = "tampered"
        self._display.message(f"stopping: {self._stop}")

    def _read_usage(self) -> Usage | None:
        try:
            usage = self._agent.read_usage()
        except UsageUnavailable as error:
            self._usage_failures += 1
            self._display.message(f"cannot read usage ({self._usage_failures}/3): {error}")
            if self._usage_failures >= MAX_USAGE_FAILURES:
                self._halt(
                    "usage_unavailable",
                    f"usage unreadable {self._usage_failures} times in a row: {error}",
                )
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
                self._halt("auth", f"the site rejected the token: {error}")
                return None
            except SiteUnavailable as error:
                if delay is None:
                    self._halt("site_unavailable", f"site unavailable after retries: {error}")
                    return None
                self._display.message(f"site unavailable ({error}); retrying in {delay}s")
                self._sleep(delay)
            except SiteError as error:
                self._halt("site_error", f"site error: {error}")
                return None
        return None

    # -- results ---------------------------------------------------------------------------

    def _poll(self) -> bool:
        finished = False
        for session_id, (spec, session) in list(self._running.items()):
            self._follow(session_id, spec)
            outcome = session.poll()
            if outcome is None:
                continue
            self._follow(session_id, spec)  # the lines written between the read and the exit
            if self._follower is not None:
                self._follower.forget(session_id)
            finished = True
            del self._running[session_id]
            self._started_at.pop(session_id, None)
            self._summary.sessions.append((spec, outcome))
            self._record(spec.queue.key, outcome)
        return finished

    def _follow(self, session_id: str, spec: SessionSpec) -> None:
        if self._follower is not None:
            self._follower.flush(session_id, events_path(spec))

    def _record(self, key: str, outcome: SessionOutcome) -> None:
        memory = self._memory
        if outcome.usage_limited:
            self._halt("usage_limited", "Codex usage limit reached")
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
        outcomes = [outcome for _, outcome in self._summary.sessions]
        reports = [o.report for o in outcomes if o.report is not None and not o.failed]
        self._display.update(
            RunState(
                run_dir=self._run_dir,
                queues=self._queues,
                running=[(i, s.queue_key) for i, (_, s) in self._running.items()],
                completed=len(self._summary.sessions),
                dropped={**self._memory.run_dropped, **self._memory.pass_dropped},
                usage=self._usage,
                finished=sum(r.finished for r in reports),
                skipped=sum(r.skipped for r in reports),
                failed=sum(1 for o in outcomes if o.failed),
            )
        )
