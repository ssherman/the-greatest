"""Scripted stand-ins for the site, the agent and the display."""

from __future__ import annotations

from dataclasses import dataclass, field

from queue_runner.codex.events import Report, SessionOutcome
from queue_runner.codex.usage import Usage
from queue_runner.site import QueueInfo


def queue(key="author_facts", waiting=1, batch_limit=1, lease_minutes=30):
    return QueueInfo(key, key.title(), waiting, lease_minutes, batch_limit, f"Work {key}.")


def usage(used=10.0):
    return Usage(used, None, 10080, False)


def ok(claimed=1, key="author_facts"):
    report = Report(key, claimed, claimed, 0, 0, "")
    return SessionOutcome(report, 10, 5, 2, False, False, None)


def failed(error="boom", usage_limited=False):
    return SessionOutcome(None, 0, 0, 0, usage_limited, True, error)


def _next(script, calls):
    item = script[min(len(calls), len(script) - 1)]
    calls.append(item)
    if isinstance(item, Exception):
        raise item
    return item


class FakeSite:
    """`script` items are returned in order (the last repeats); exceptions are raised."""

    MAX_CALLS = 60  # a regression that loops forever fails here instead of hanging

    def __init__(self, script):
        self.script = script
        self.calls = []

    def list_queues(self, default_claims, claims):
        assert len(self.calls) < self.MAX_CALLS, "site polled too often: the run did not stop"
        return _next(self.script, self.calls)


class FakeSession:
    def __init__(self, spec, outcome, polls_before_done=0):
        self.spec = spec
        self.session_id = spec.session_id
        self.queue_key = spec.queue.key
        self._outcome = outcome
        self._polls_left = polls_before_done
        self.stopped = False
        self.finished = False

    def poll(self):
        if self._outcome is None:
            return None
        if self._polls_left > 0:
            self._polls_left -= 1
            return None
        self.finished = True
        return self._outcome

    def stop(self):
        self.stopped = True


class FakeAgent:
    """`outcomes` maps a queue key to a list of outcomes (the last repeats)."""

    def __init__(
        self, outcomes=None, usages=None, polls_before_done=0, prepare_error=None, start_error=None,
        checks=None,
    ):  # fmt: skip
        self.outcomes = outcomes or {}
        self.usages = usages or [usage()]
        self.polls_before_done = polls_before_done
        self.prepare_error = prepare_error
        self.start_error = start_error
        self.checks = checks or [[]]  # per call: a problem list, or an exception to raise
        self.check_calls = []
        self.prepared = 0
        self.started = []
        self.sessions = []
        self.usage_calls = []

    def prepare(self):
        self.prepared += 1
        if self.prepare_error:
            raise self.prepare_error

    def start(self, spec):
        if self.start_error:
            raise self.start_error
        script = self.outcomes.get(spec.queue.key, [ok(key=spec.queue.key)])
        seen = sum(1 for s in self.started if s.queue.key == spec.queue.key)
        outcome = script[min(seen, len(script) - 1)]
        self.started.append(spec)
        polls = self.polls_before_done
        if isinstance(polls, list):
            polls = polls[min(len(self.started) - 1, len(polls) - 1)]
        session = FakeSession(spec, outcome, polls)
        self.sessions.append(session)
        return session

    def read_usage(self):
        return _next(self.usages, self.usage_calls)

    def check(self):
        return _next(self.checks, self.check_calls)


@dataclass
class RecordingDisplay:
    states: list = field(default_factory=list)
    messages: list = field(default_factory=list)

    def update(self, state):
        self.states.append(state)

    def message(self, text):
        self.messages.append(text)
