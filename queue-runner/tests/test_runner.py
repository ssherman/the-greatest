from datetime import datetime, timedelta

import pytest

from fakes import FakeAgent, FakeSite, RecordingDisplay, failed, ok, queue, usage
from queue_runner.agent import AgentError, CheckUnavailable
from queue_runner.codex.usage import UsageUnavailable
from queue_runner.config import Config
from queue_runner.follow import Follower
from queue_runner.runner import Runner
from queue_runner.site import SiteAuthError, SiteUnavailable


def make(tmp_path, site, agent, follow=False, **cfg):
    cfg = Config(
        site_url="https://x.test", token="tok", image="img", run_root=tmp_path / "runs", **cfg
    )
    sleeps = []
    elapsed = [0.0]

    def sleep(seconds):
        sleeps.append(seconds)
        elapsed[0] += seconds

    def clock():
        return datetime(2026, 12, 20, 9, 0, 0) + timedelta(seconds=elapsed[0])

    display = RecordingDisplay()
    follower = Follower(display.message) if follow else None
    runner = Runner(cfg, site, agent, display, sleep=sleep, clock=clock, follower=follower)
    runner._elapsed = elapsed
    return runner, sleeps, display


def test_run_drains_and_exits(tmp_path):
    site = FakeSite([[queue("a", waiting=2)], [queue("a", waiting=0)]])
    agent = FakeAgent()
    runner, _, display = make(tmp_path, site, agent)

    summary = runner.run(watch=False)

    assert agent.prepared == 1
    assert [s.session_id for s in agent.started] == ["1-a", "2-a"]
    assert all(s.token == "tok" for s in agent.started)
    assert len(summary.sessions) == 2
    assert summary.stop_reason == "no work waiting"
    assert summary.stop_kind == "done"
    assert summary.usage_start == usage() and summary.usage_end == usage()
    run_dir = agent.started[0].run_dir
    assert run_dir.parent == tmp_path / "runs" and run_dir.is_dir()
    assert display.states


def test_run_stops_when_prepare_fails(tmp_path):
    agent = FakeAgent(prepare_error=AgentError("no volume"))
    runner, _, _ = make(tmp_path, FakeSite([[queue()]]), agent)

    summary = runner.run(watch=False)

    assert agent.started == []
    assert "no volume" in summary.stop_reason


@pytest.mark.parametrize(
    ("used", "launches"), [(79.9, 1), (80.0, 0)], ids=["below-threshold", "at-threshold"]
)
def test_usage_threshold_blocks_launches(tmp_path, used, launches):
    agent = FakeAgent(usages=[usage(used)])
    runner, _, _ = make(tmp_path, FakeSite([[queue(waiting=1)], [queue(waiting=0)]]), agent)

    summary = runner.run(watch=False)

    assert len(agent.started) == launches
    if not launches:
        assert "threshold" in summary.stop_reason
        assert summary.stop_kind == "usage_threshold"
        assert summary.usage_end == usage(used)


def test_usage_limited_outcome_stops_launching(tmp_path):
    limited = failed("usage limit", usage_limited=True)
    agent = FakeAgent({"a": [limited]})
    runner, _, _ = make(tmp_path, FakeSite([[queue("a", waiting=9)]]), agent, concurrency=1)

    summary = runner.run(watch=False)

    assert len(agent.started) == 1
    assert "usage limit" in summary.stop_reason
    assert summary.stop_kind == "usage_limited"


def test_usage_limited_without_failure_still_stops(tmp_path):
    outcome = ok()
    outcome = type(outcome)(**{**outcome.__dict__, "usage_limited": True})
    agent = FakeAgent({"a": [outcome]})
    runner, _, _ = make(tmp_path, FakeSite([[queue("a", waiting=9)]]), agent, concurrency=1)

    runner.run(watch=False)

    assert len(agent.started) == 1


def test_two_failures_drop_queue(tmp_path):
    agent = FakeAgent({"a": [failed()]})
    both = [queue("a", waiting=9), queue("b", waiting=1)]
    site = FakeSite([both, both, both, [queue("a", waiting=9), queue("b", waiting=0)]])
    runner, _, _ = make(tmp_path, site, agent, concurrency=1)

    summary = runner.run(watch=False)

    keys = [s.queue.key for s in agent.started]
    assert keys[:2] == ["a", "a"]
    assert "a" in summary.dropped
    assert "b" in keys
    assert keys.count("a") == 2


def test_success_resets_failure_count(tmp_path):
    agent = FakeAgent({"a": [failed(), ok(), failed(), ok()]})
    site = FakeSite([[queue("a", waiting=9)]] * 4 + [[queue("a", waiting=0)]])
    runner, _, _ = make(tmp_path, site, agent, concurrency=1)

    summary = runner.run(watch=False)

    assert summary.dropped == {}
    assert len(agent.started) == 4


def test_zero_claims_twice_drops_queue(tmp_path):
    agent = FakeAgent({"a": [ok(claimed=0, key="a")]})
    site = FakeSite([[queue("a", waiting=9)]])
    runner, _, _ = make(tmp_path, site, agent, concurrency=1)

    summary = runner.run(watch=False)

    assert len(agent.started) == 2
    assert "a" in summary.dropped


def test_failed_session_does_not_count_as_zero_claim(tmp_path):
    agent = FakeAgent({"a": [failed(), ok(claimed=0, key="a"), failed()]})
    site = FakeSite([[queue("a", waiting=9)]])
    runner, _, _ = make(tmp_path, site, agent, concurrency=1)

    runner.run(watch=False)

    # failed, zero, failed (2nd failure of a different streak) -> failure count is 1, 0, 1
    assert len(agent.started) >= 4


def test_zero_claim_drop_clears_on_next_watch_pass(tmp_path):
    agent = FakeAgent({"a": [ok(claimed=0, key="a"), ok(claimed=0, key="a"), ok(key="a")]})
    site = FakeSite([[queue("a", waiting=9)]] * 4 + [[queue("a", waiting=0)]])
    runner, sleeps, _ = make(tmp_path, site, agent, concurrency=1, watch_interval_s=600)
    sleeps_seen = []

    def sleep(seconds):
        sleeps_seen.append(seconds)
        if seconds == 600 and len(agent.started) >= 3:
            raise KeyboardInterrupt

    runner._sleep = sleep

    summary = runner.run(watch=True)

    assert 600 in sleeps_seen
    assert len(agent.started) >= 3
    assert summary.stop_reason == "interrupted; the final Codex-home check was skipped"


def test_site_auth_error_stops_run(tmp_path):
    runner, _, _ = make(
        tmp_path,
        FakeSite([SiteAuthError("site answered 401: ... renew it")]),
        FakeAgent(),
    )

    summary = runner.run(watch=False)

    assert "rejected the token" in summary.stop_reason and "renew" in summary.stop_reason
    assert summary.stop_kind == "auth"


def test_site_unavailable_retries_then_stops(tmp_path):
    site = FakeSite([SiteUnavailable("down")])
    runner, sleeps, _ = make(tmp_path, site, FakeAgent())

    summary = runner.run(watch=False)

    assert sleeps == [30, 60, 120]
    assert len(site.calls) == 4
    assert "unavailable" in summary.stop_reason
    assert summary.stop_kind == "site_unavailable"


def test_site_unavailable_recovers(tmp_path):
    site = FakeSite([SiteUnavailable("down"), [queue(waiting=1)], [queue(waiting=0)]])
    agent = FakeAgent()
    runner, sleeps, _ = make(tmp_path, site, agent)

    runner.run(watch=False)

    assert sleeps == [30]
    assert len(agent.started) == 1


def test_usage_unreadable_blocks_launches(tmp_path):
    agent = FakeAgent(usages=[UsageUnavailable("nope")])
    runner, sleeps, _ = make(tmp_path, FakeSite([[queue(waiting=3)]]), agent)

    summary = runner.run(watch=False)

    assert agent.started == []
    assert len(agent.usage_calls) == 3
    assert summary.stop_kind == "usage_unavailable"
    assert "usage" in summary.stop_reason
    assert summary.usage_start is None


def test_usage_unreadable_twice_then_readable_launches(tmp_path):
    agent = FakeAgent(usages=[UsageUnavailable("x"), UsageUnavailable("x"), usage()])
    runner, _, _ = make(tmp_path, FakeSite([[queue(waiting=1)], [queue(waiting=0)]]), agent)

    runner.run(watch=False)

    assert len(agent.started) == 1


def test_concurrency_limits_running_sessions(tmp_path):
    agent = FakeAgent(polls_before_done=2)
    site = FakeSite([[queue("a", waiting=9)]] * 6 + [[queue("a", waiting=0)]])
    runner, _, display = make(tmp_path, site, agent, concurrency=3)

    runner.run(watch=False)

    assert max(len(state.running) for state in display.states) == 3


def test_free_slots_are_refilled_while_sessions_run(tmp_path):
    site = FakeSite(
        [
            [queue("a", waiting=1), queue("b", waiting=50)],
            [queue("a", waiting=0), queue("b", waiting=50)],
            [queue("a", waiting=0), queue("b", waiting=0)],
        ]
    )
    agent = FakeAgent({"a": [ok(claimed=0, key="a")]}, polls_before_done=30)
    runner, _, _ = make(tmp_path, site, agent, concurrency=4)
    a_running_when_b_started = []
    real_start = agent.start

    def start(spec):
        if spec.queue.key == "b" and not a_running_when_b_started:
            a_running_when_b_started.append(not agent.sessions[0].finished)
        return real_start(spec)

    agent.start = start

    runner.run(watch=False)

    assert a_running_when_b_started == [True]


def test_recent_window_counts_only_young_sessions(tmp_path):
    site = FakeSite([[queue("a", waiting=2)]] * 3 + [[queue("a", waiting=0)]])
    agent = FakeAgent(polls_before_done=100)
    runner, _, _ = make(tmp_path, site, agent, concurrency=4)
    start_times = []
    real_start = agent.start

    def start(spec):
        start_times.append(runner._elapsed[0])
        return real_start(spec)

    agent.start = start

    runner.run(watch=False)

    # two at once, none at the 60 s round (they may not have claimed yet), two more at 120 s
    assert start_times == [0, 0, 120, 120]


def test_unexpected_error_stops_running_sessions_and_propagates(tmp_path):
    agent = FakeAgent(polls_before_done=1000)
    runner, _, display = make(tmp_path, FakeSite([[queue("a", waiting=2)]]), agent, concurrency=2)
    original = display.update

    def update(state):
        original(state)
        if state.running:
            raise RuntimeError("display broke")

    display.update = update

    with pytest.raises(RuntimeError, match="display broke"):
        runner.run(watch=False)

    assert agent.sessions and all(s.stopped for s in agent.sessions)


def test_failed_start_drains_healthy_sessions(tmp_path):
    agent = FakeAgent(polls_before_done=3)
    runner, _, _ = make(tmp_path, FakeSite([[queue("a", waiting=2)]]), agent, concurrency=2)
    real_start = agent.start

    def start(spec):
        if agent.started:
            raise AgentError("docker gone")
        return real_start(spec)

    agent.start = start

    summary = runner.run(watch=False)

    assert summary.stop_kind == "agent_error"
    assert not agent.sessions[0].stopped
    assert len(summary.sessions) == 1


def test_interrupt_keeps_the_earlier_stop_reason_in_the_message(tmp_path):
    limited = failed("usage limit", usage_limited=True)
    agent = FakeAgent({"a": [limited, ok(key="a")]}, polls_before_done=[0, 1000])
    runner, _, _ = make(tmp_path, FakeSite([[queue("a", waiting=2)]]), agent, concurrency=2)

    def sleep(seconds):
        raise KeyboardInterrupt

    runner._sleep = sleep

    summary = runner.run(watch=False)

    assert summary.stop_kind == "interrupted"
    assert summary.stop_reason.startswith("interrupted")
    assert "usage limit" in summary.stop_reason
    assert agent.sessions[1].stopped


def test_all_queues_dropped_is_reported(tmp_path):
    agent = FakeAgent({"a": [failed()]})
    site = FakeSite([[queue("a", waiting=9)]] * 5)
    runner, _, _ = make(tmp_path, site, agent, concurrency=1)

    summary = runner.run(watch=False)

    assert summary.stop_kind == "all_failed"
    assert "dropped" in summary.stop_reason


def test_queues_dropped_only_for_claiming_nothing_stay_all_dropped(tmp_path):
    agent = FakeAgent({"a": [ok(claimed=0, key="a")]})
    site = FakeSite([[queue("a", waiting=9)]] * 6)
    runner, _, _ = make(tmp_path, site, agent, concurrency=1)

    assert runner.run(watch=False).stop_kind == "all_dropped"


def test_interrupt_stops_sessions_and_summarises(tmp_path):
    agent = FakeAgent(polls_before_done=1000)
    site = FakeSite([[queue("a", waiting=2)]])
    runner, _, _ = make(tmp_path, site, agent, concurrency=2)

    def sleep(seconds):
        raise KeyboardInterrupt

    runner._sleep = sleep

    summary = runner.run(watch=False)

    assert summary.stop_reason.startswith("interrupted")
    assert summary.stop_kind == "interrupted"
    assert len(agent.sessions) == 2
    assert all(s.stopped for s in agent.sessions)
    assert summary.sessions == []


def test_watch_sleeps_then_runs_again(tmp_path):
    site = FakeSite([[queue("a", waiting=0)], [queue("a", waiting=1)], [queue("a", waiting=0)]])
    agent = FakeAgent()
    runner, _, _ = make(tmp_path, site, agent, watch_interval_s=600)
    seen = []

    def sleep(seconds):
        seen.append(seconds)
        if len(seen) == 2:
            raise KeyboardInterrupt

    runner._sleep = sleep

    runner.run(watch=True)

    assert seen == [600, 600]
    assert len(agent.started) == 1


def test_failed_check_stops_everything_resets_and_names_the_sessions(tmp_path):
    agent = FakeAgent(polls_before_done=99, checks=[[], ["config.toml changed"]])
    site = FakeSite([[queue("a", waiting=5)]])
    runner, _, _ = make(tmp_path, site, agent, concurrency=2)

    summary = runner.run(watch=False)

    assert [s.session_id for s in agent.started] == ["1-a"]
    assert agent.sessions[0].stopped
    assert agent.prepared == 2  # the start of the run, then the reset
    assert summary.stop_kind == "tampered"
    assert "config.toml changed" in summary.stop_reason
    assert "1-a" in summary.stop_reason


def test_failed_check_names_sessions_finished_since_the_last_passing_check(tmp_path):
    agent = FakeAgent(checks=[[], ["skills appeared"]])
    site = FakeSite([[queue("a", waiting=5)]])
    runner, _, _ = make(tmp_path, site, agent, concurrency=1)

    summary = runner.run(watch=False)

    assert [s.session_id for s in agent.started] == ["1-a"]
    assert summary.stop_kind == "tampered"
    assert "1-a" in summary.stop_reason and "skills appeared" in summary.stop_reason
    assert agent.prepared == 2


def test_a_passing_check_clears_the_sessions_that_came_before_it(tmp_path):
    agent = FakeAgent(checks=[[], [], ["AGENTS.md appeared"]])
    site = FakeSite([[queue("a", waiting=5)]])
    runner, _, _ = make(tmp_path, site, agent, concurrency=1)

    summary = runner.run(watch=False)

    assert [s.session_id for s in agent.started] == ["1-a", "2-a"]
    assert "2-a" in summary.stop_reason and "1-a" not in summary.stop_reason


def test_the_end_of_run_check_catches_the_last_sessions(tmp_path):
    agent = FakeAgent(checks=[[], ["hooks appeared"]])
    site = FakeSite([[queue("a", waiting=1)], [queue("a", waiting=0)]])
    runner, _, _ = make(tmp_path, site, agent)

    summary = runner.run(watch=False)

    assert len(agent.started) == 1
    assert len(agent.check_calls) == 2
    assert agent.prepared == 2
    assert summary.stop_kind == "tampered"
    assert "1-a" in summary.stop_reason and "hooks appeared" in summary.stop_reason


def test_a_clean_run_checks_before_each_start_and_at_the_end(tmp_path):
    agent = FakeAgent()
    site = FakeSite([[queue("a", waiting=2)], [queue("a", waiting=0)]])
    runner, _, _ = make(tmp_path, site, agent)

    summary = runner.run(watch=False)

    assert len(agent.check_calls) == 3
    assert agent.prepared == 1
    assert summary.stop_kind == "done"


def test_tampering_wins_over_an_earlier_stop_reason(tmp_path):
    agent = FakeAgent(usages=[usage(79.0), usage(85.0)], checks=[[], ["plugins appeared"]])
    site = FakeSite([[queue("a", waiting=1)]])
    runner, _, _ = make(tmp_path, site, agent)

    summary = runner.run(watch=False)

    assert summary.stop_kind == "tampered"


def test_unreadable_check_blocks_launches_and_stops_after_three(tmp_path):
    agent = FakeAgent(checks=[CheckUnavailable("docker is down")])
    runner, _, _ = make(tmp_path, FakeSite([[queue(waiting=3)]]), agent)

    summary = runner.run(watch=False)

    assert agent.started == []
    assert len(agent.check_calls) == 3
    assert summary.stop_kind == "check_unavailable"
    assert "docker is down" in summary.stop_reason
    assert agent.prepared == 1


def test_unreadable_check_twice_then_readable_launches(tmp_path):
    agent = FakeAgent(checks=[CheckUnavailable("x"), CheckUnavailable("x"), []])
    site = FakeSite([[queue(waiting=1)]] * 3 + [[queue(waiting=0)]])
    runner, _, _ = make(tmp_path, site, agent)

    summary = runner.run(watch=False)

    assert len(agent.started) == 1
    assert summary.stop_kind == "done"


def test_unreadable_final_check_is_added_to_the_reason(tmp_path):
    agent = FakeAgent(checks=[[], CheckUnavailable("docker is down")])
    site = FakeSite([[queue("a", waiting=1)], [queue("a", waiting=0)]])
    runner, _, _ = make(tmp_path, site, agent)

    summary = runner.run(watch=False)

    assert summary.stop_kind == "done"
    assert "the final Codex-home check could not run: docker is down" in summary.stop_reason
