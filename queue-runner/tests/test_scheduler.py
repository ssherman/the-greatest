from fakes import queue
from queue_runner.scheduler import next_launches


def keys(launches):
    return [q.key for q in launches]


def test_next_launches_respects_order():
    queues = [queue("a", waiting=0), queue("b", waiting=2), queue("c", waiting=5)]

    assert keys(next_launches(queues, {}, set(), 4)) == ["b", "b"]


def test_next_launches_skips_dropped():
    queues = [queue("a", waiting=3), queue("b", waiting=1)]

    assert keys(next_launches(queues, {}, {"a"}, 4)) == ["b"]


def test_next_launches_caps_by_batches_and_slots():
    assert keys(next_launches([queue("a", waiting=5, batch_limit=2)], {}, set(), 10)) == ["a"] * 3
    assert keys(next_launches([queue("a", waiting=5, batch_limit=2)], {}, set(), 2)) == ["a"] * 2
    assert keys(next_launches([queue("a", waiting=5, batch_limit=2)], {"a": 2}, set(), 10)) == ["a"]
    assert next_launches([queue("a", waiting=5, batch_limit=2)], {"a": 3}, set(), 10) == []


def test_only_recent_sessions_are_subtracted():
    # three long-running sessions are not in `recent`: waiting already excludes what they claimed
    assert keys(next_launches([queue("a", waiting=2, batch_limit=2)], {}, set(), 4)) == ["a"]
    assert next_launches([queue("a", waiting=5)], {}, set(), 0) == []


def test_lower_queue_waits_for_higher():
    queues = [queue("a", waiting=1), queue("b", waiting=9)]

    # a is already covered by its running session; b must still wait
    assert next_launches(queues, {"a": 1}, set(), 3) == []


def test_claims_per_session_scale_the_session_count():
    q = queue("a", waiting=10, batch_limit=2)

    assert len(next_launches([q], {}, set(), 9)) == 5  # default 1 claim: 2 rows each
    assert len(next_launches([q], {}, set(), 9, default_claims=2)) == 3  # 4 rows each
    assert len(next_launches([q], {}, set(), 9, 1, {"a": 5})) == 1  # per-queue override wins
    assert len(next_launches([q], {"a": 1}, set(), 9, default_claims=2)) == 2
