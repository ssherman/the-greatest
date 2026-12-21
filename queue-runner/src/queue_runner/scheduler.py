"""Which queues to start next. Pure: no clock, no network."""

from __future__ import annotations

import math

from queue_runner.site import QueueInfo


def next_launches(
    queues: list[QueueInfo], running: dict[str, int], dropped: set[str], free_slots: int
) -> list[QueueInfo]:
    """The first queue in list order that has work, repeated once per session it can still use.

    A lower queue is never returned while a higher one has work waiting, even when the higher one
    needs nothing more right now: its sessions are already running and the lower queue waits.
    """
    for queue in queues:
        if queue.waiting <= 0 or queue.key in dropped:
            continue
        batches = math.ceil(queue.waiting / max(queue.batch_limit, 1))
        count = min(free_slots, batches - running.get(queue.key, 0))
        return [queue] * max(count, 0)
    return []
