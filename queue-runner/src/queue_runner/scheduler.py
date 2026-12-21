"""Which queues to start next. Pure: no clock, no network."""

from __future__ import annotations

import math

from queue_runner.site import QueueInfo


def next_launches(
    queues: list[QueueInfo],
    recent: dict[str, int],
    dropped: set[str],
    free_slots: int,
    default_claims: int = 1,
    claims: dict[str, int] | None = None,
) -> list[QueueInfo]:
    """The first queue in list order that has work, repeated once per session it can still use.

    `waiting` already excludes rows that running sessions have claimed, so only sessions launched
    recently (they may not have claimed yet) are subtracted; `recent` counts those per queue.
    A session claims up to `batch_limit * claims` rows (claims from `claims[key]`, else
    `default_claims`), so a queue needs `ceil(waiting / (batch_limit * claims))` sessions.

    A lower queue is never returned while a higher one has work waiting, even when the higher one
    needs nothing more right now: its sessions are already running and the lower queue waits.
    """
    for queue in queues:
        if queue.waiting <= 0 or queue.key in dropped:
            continue
        per_session = max(queue.batch_limit, 1) * (claims or {}).get(queue.key, default_claims)
        batches = math.ceil(queue.waiting / per_session)
        count = min(free_slots, batches - recent.get(queue.key, 0))
        return [queue] * max(count, 0)
    return []
