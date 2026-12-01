"""The concurrency cap and per-host politeness (spec §3).

Bulk fetches to the same host queue on a per-host lock, so their starts are at
least `host_interval_s` apart. A bulk fetch waiting on its host holds no global
slot, so a burst to one site never starves the others.

Interactive fetches (an admin waiting on the answer) get two privileges. Bulk
never holds more than `max_concurrency - interactive_reserved` slots, so the
reserved ones are always free for interactive work; and a freed slot goes to a
waiting interactive fetch before any waiting bulk one. An interactive fetch
skips the host lock, so it never queues behind bulk fetches that are waiting
for a slot. It still keeps the per-host interval: the start time is claimed
atomically once its slot is held, and any wait for that claimed time happens
while holding the slot (bounded by the interval, and a wait longer than the
budget times out at once instead of sleeping).
"""

from __future__ import annotations

import asyncio
import contextlib
import math
import time
from collections.abc import AsyncIterator, Callable
from typing import Literal

from fetcher.budget import Budget, StageTimeout

Priority = Literal["interactive", "bulk"]


class Limiter:
    def __init__(
        self,
        max_concurrency: int,
        host_interval_s: float,
        clock: Callable[[], float] = time.monotonic,
        interactive_reserved: int = 0,
    ) -> None:
        self._max = max_concurrency
        self._bulk_max = max_concurrency - interactive_reserved
        self._interval = host_interval_s
        self._clock = clock
        self._host_locks: dict[str, asyncio.Lock] = {}
        self._last_start: dict[str, float] = {}
        # unlike asyncio.Semaphore, a newcomer can take a freed slot ahead of a woken waiter; the
        # window is tiny and bounded by the budget
        self._cond = asyncio.Condition()
        self._held = 0
        self._held_bulk = 0
        self._interactive_waiting = 0

    @contextlib.asynccontextmanager
    async def slot(
        self, host: str, budget: Budget, priority: Priority = "bulk"
    ) -> AsyncIterator[bool]:
        """Hold one browser slot for a fetch to `host`, yielding whether the
        fetch had to wait. Raises StageTimeout naming the wait that ran out."""
        interactive = priority == "interactive"
        lock = self._host_locks.setdefault(host, asyncio.Lock())
        waited = False
        lock_held = False
        slot_held = False
        try:
            if not interactive:
                waited = lock.locked()
                await budget.run(lock.acquire(), "waiting for host spacing")
                lock_held = True
                gap = self._last_start.get(host, -math.inf) + self._interval - self._clock()
                if gap > 0:
                    waited = True
                    if gap >= budget.remaining():
                        raise StageTimeout("waiting for host spacing")
                    await asyncio.sleep(gap)
            slot_waited = await budget.run(self._acquire(interactive), "waiting for a slot")
            slot_held = True
            waited = waited or slot_waited
            waited = await self._claim_start(host, budget) or waited
        except BaseException:
            if slot_held:
                await self._release(interactive)
            raise
        finally:
            if lock_held:
                lock.release()
        try:
            yield waited
        finally:
            await self._release(interactive)

    async def _acquire(self, interactive: bool) -> bool:
        """Take a slot, returning whether it had to wait for one. Counters change
        only on success, and the interactive waiter count is undone in a finally,
        so a budget cancellation leaves nothing behind."""
        async with self._cond:
            if interactive:
                waited = not self._interactive_may_enter()
                if waited:
                    self._interactive_waiting += 1
                    try:
                        await self._cond.wait_for(self._interactive_may_enter)
                    finally:
                        self._interactive_waiting -= 1
                        # bulk held back only by this waiter may be eligible now
                        self._cond.notify_all()
                self._held += 1
            else:
                waited = not self._bulk_may_enter()
                if waited:
                    await self._cond.wait_for(self._bulk_may_enter)
                self._held += 1
                self._held_bulk += 1
            return waited

    def _interactive_may_enter(self) -> bool:
        return self._held < self._max

    def _bulk_may_enter(self) -> bool:
        return (
            self._held < self._max
            and self._held_bulk < self._bulk_max
            and self._interactive_waiting == 0
        )

    async def _release(self, interactive: bool) -> None:
        async with self._cond:
            self._held -= 1
            if not interactive:
                self._held_bulk -= 1
            self._cond.notify_all()

    async def _claim_start(self, host: str, budget: Budget) -> bool:
        """Reserve this fetch's start time for `host`, then wait for it. The read
        and the write of `_last_start` have no await between them, so two fetches
        can never claim the same moment. Returns whether it had to wait."""
        now = self._clock()
        start_at = max(now, self._last_start.get(host, -math.inf) + self._interval)
        if start_at - now >= budget.remaining() and start_at > now:
            raise StageTimeout("waiting for host spacing")
        # a cancelled sleep leaves this future start in place: errs toward politeness (intended)
        self._last_start[host] = start_at
        if start_at > now:
            await asyncio.sleep(start_at - now)
            return True
        return False
