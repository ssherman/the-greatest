import asyncio
import time

import pytest

from fetcher.budget import Budget, StageTimeout
from fetcher.limiter import Limiter

pytestmark = pytest.mark.anyio


async def test_no_more_than_max_concurrency_slots_are_held_at_once():
    limiter = Limiter(max_concurrency=2, host_interval_s=0)
    holding = 0
    peak = 0

    async def fetch(host):
        nonlocal holding, peak
        async with limiter.slot(host, Budget(5)):
            holding += 1
            peak = max(peak, holding)
            await asyncio.sleep(0.05)
            holding -= 1

    await asyncio.gather(*(fetch(f"h{i}.example") for i in range(5)))
    assert peak == 2


async def test_starts_to_the_same_host_are_spaced_by_the_interval():
    limiter = Limiter(max_concurrency=2, host_interval_s=0.2)
    starts = []

    async def fetch():
        async with limiter.slot("a.example", Budget(5)):
            starts.append(time.monotonic())

    await asyncio.gather(fetch(), fetch(), fetch())
    gaps = [later - earlier for earlier, later in zip(starts, starts[1:], strict=False)]
    assert all(gap >= 0.19 for gap in gaps), gaps


async def test_different_hosts_are_not_spaced_from_each_other():
    limiter = Limiter(max_concurrency=2, host_interval_s=1.0)
    started = time.monotonic()
    async with limiter.slot("a.example", Budget(5)):
        pass
    async with limiter.slot("b.example", Budget(5)):
        pass
    assert time.monotonic() - started < 0.1


async def test_a_spacing_wait_longer_than_the_budget_times_out_at_once():
    limiter = Limiter(max_concurrency=2, host_interval_s=10.0)
    async with limiter.slot("a.example", Budget(5)):
        pass
    started = time.monotonic()
    with pytest.raises(StageTimeout) as caught:
        async with limiter.slot("a.example", Budget(0.5)):
            pass
    assert caught.value.stage == "waiting for host spacing"
    assert time.monotonic() - started < 0.1  # did not sleep the budget out first


async def test_a_slot_wait_longer_than_the_budget_times_out_and_leaks_no_slot():
    limiter = Limiter(max_concurrency=1, host_interval_s=0)
    release = asyncio.Event()

    async def holder():
        async with limiter.slot("a.example", Budget(5)):
            await release.wait()

    task = asyncio.create_task(holder())
    await asyncio.sleep(0.01)
    with pytest.raises(StageTimeout) as caught:
        async with limiter.slot("b.example", Budget(0.1)):
            pass
    assert caught.value.stage == "waiting for a slot"
    release.set()
    await task
    async with limiter.slot("c.example", Budget(0.1)):  # the slot came back
        pass


async def test_a_spacing_timeout_does_not_leak_the_host_lock():
    limiter = Limiter(max_concurrency=2, host_interval_s=0.2)
    async with limiter.slot("a.example", Budget(5)):
        pass
    with pytest.raises(StageTimeout) as caught:
        async with limiter.slot("a.example", Budget(0.05)):
            pass
    assert caught.value.stage == "waiting for host spacing"
    await asyncio.sleep(0.25)  # let the interval pass
    async with limiter.slot("a.example", Budget(0.5)):
        pass  # would time out on "waiting for host spacing" if the lock leaked


async def test_a_slot_timeout_does_not_leak_the_host_lock():
    limiter = Limiter(max_concurrency=1, host_interval_s=0)
    release = asyncio.Event()

    async def holder():
        async with limiter.slot("a.example", Budget(5)):
            await release.wait()

    task = asyncio.create_task(holder())
    await asyncio.sleep(0.01)
    with pytest.raises(StageTimeout) as caught:
        async with limiter.slot("b.example", Budget(0.1)):
            pass
    assert caught.value.stage == "waiting for a slot"
    release.set()
    await task
    async with limiter.slot("b.example", Budget(0.5)):
        pass  # would time out on "waiting for host spacing" if b.example's own lock leaked


async def test_yields_whether_the_fetch_had_to_wait():
    limiter = Limiter(max_concurrency=2, host_interval_s=0.05)
    async with limiter.slot("a.example", Budget(5)) as waited:
        assert waited is False
    async with limiter.slot("a.example", Budget(5)) as waited:
        assert waited is True


class Holder:
    """A fetch that takes a slot, reports when it got in, and holds it until released."""

    def __init__(self, limiter, host, priority="bulk", budget_s=5):
        self.entered = asyncio.Event()
        self.release = asyncio.Event()
        self.waited = None
        self.started_at = None
        self.limiter, self.host, self.priority, self.budget_s = limiter, host, priority, budget_s
        self.task = asyncio.create_task(self._run())

    async def _run(self):
        async with self.limiter.slot(self.host, Budget(self.budget_s), self.priority) as waited:
            self.waited = waited
            self.started_at = time.monotonic()
            self.entered.set()
            await self.release.wait()

    async def finish(self):
        self.release.set()
        await self.task


async def settle():
    await asyncio.sleep(0.05)


async def test_bulk_never_holds_the_reserved_slot():
    limiter = Limiter(max_concurrency=3, host_interval_s=0, interactive_reserved=1)
    holding = 0
    peak = 0

    async def fetch(host):
        nonlocal holding, peak
        async with limiter.slot(host, Budget(5), "bulk"):
            holding += 1
            peak = max(peak, holding)
            await asyncio.sleep(0.05)
            holding -= 1

    await asyncio.gather(*(fetch(f"h{i}.example") for i in range(6)))
    assert peak == 2


async def test_an_interactive_fetch_takes_the_reserved_slot_at_once_while_bulk_is_full():
    limiter = Limiter(max_concurrency=3, host_interval_s=0, interactive_reserved=1)
    bulk = [Holder(limiter, f"h{i}.example") for i in range(2)]
    for holder in bulk:
        await holder.entered.wait()
    third = Holder(limiter, "x.example", "bulk")  # queued: the last slot is reserved
    await settle()
    assert not third.entered.is_set()

    started = time.monotonic()
    async with limiter.slot("x.example", Budget(5), "interactive") as waited:
        assert time.monotonic() - started < 0.5
        assert waited is False

    for holder in [*bulk, third]:
        await holder.finish()


async def test_interactive_may_use_any_free_slot():
    limiter = Limiter(max_concurrency=3, host_interval_s=0, interactive_reserved=1)
    holding = 0
    peak = 0

    async def fetch(host):
        nonlocal holding, peak
        async with limiter.slot(host, Budget(5), "interactive"):
            holding += 1
            peak = max(peak, holding)
            await asyncio.sleep(0.05)
            holding -= 1

    await asyncio.gather(*(fetch(f"h{i}.example") for i in range(3)))
    assert peak == 3


async def test_a_freed_slot_goes_to_a_waiting_interactive_before_a_waiting_bulk():
    limiter = Limiter(max_concurrency=3, host_interval_s=0, interactive_reserved=1)
    bulk_a = Holder(limiter, "a.example")
    bulk_c = Holder(limiter, "c.example")
    interactive_1 = Holder(limiter, "i1.example", "interactive")
    for holder in (bulk_a, bulk_c, interactive_1):
        await holder.entered.wait()

    bulk_b = Holder(limiter, "b.example")
    interactive_2 = Holder(limiter, "i2.example", "interactive")
    await settle()
    assert not bulk_b.entered.is_set()
    assert not interactive_2.entered.is_set()

    await bulk_a.finish()
    await asyncio.wait_for(interactive_2.entered.wait(), 1)
    await settle()
    # held back by the global cap (the ordering is proven at A's release)
    assert not bulk_b.entered.is_set()

    await bulk_c.finish()
    await asyncio.wait_for(bulk_b.entered.wait(), 1)
    for holder in (bulk_b, interactive_1, interactive_2):
        await holder.finish()


async def test_an_interactive_fetch_does_not_queue_behind_bulk_waiting_on_its_host():
    interval = 0.2
    limiter = Limiter(max_concurrency=3, host_interval_s=interval, interactive_reserved=1)
    async with limiter.slot("a.example", Budget(5)):
        first_start = time.monotonic()
    fillers = [Holder(limiter, "b.example"), Holder(limiter, "c.example")]
    for holder in fillers:
        await holder.entered.wait()
    # holds a.example's host lock, then waits for a slot
    waiting_bulk = Holder(limiter, "a.example")

    interactive = Holder(limiter, "a.example", "interactive")
    await asyncio.wait_for(interactive.entered.wait(), 1)
    assert interactive.started_at - first_start >= interval - 0.01
    assert interactive.started_at - first_start < interval + 0.3
    assert not waiting_bulk.entered.is_set()

    for holder in (interactive, *fillers):
        await holder.finish()
    await asyncio.wait_for(waiting_bulk.entered.wait(), 2)
    # the interactive start slipped in after the bulk fetch's spacing check: the bulk fetch's
    # post-slot spacing wait pushes its start back a full interval
    assert waiting_bulk.started_at - first_start >= 2 * interval - 0.01
    await waiting_bulk.finish()


async def test_interactive_starts_to_one_host_are_spaced():
    limiter = Limiter(max_concurrency=3, host_interval_s=0.2, interactive_reserved=1)
    starts = []

    async def fetch():
        async with limiter.slot("a.example", Budget(5), "interactive"):
            starts.append(time.monotonic())

    await asyncio.gather(fetch(), fetch(), fetch())
    assert len(starts) == 3
    gaps = [later - earlier for earlier, later in zip(starts, starts[1:], strict=False)]
    assert all(gap >= 0.19 for gap in gaps), gaps


async def test_an_event_loop_stall_does_not_bunch_starts_to_one_host():
    # Spacing is between actual starts: fetches whose waits all ran out during a stall must not
    # start back to back when the loop resumes.
    limiter = Limiter(max_concurrency=3, host_interval_s=0.2, interactive_reserved=1)
    starts = []

    async def fetch(priority):
        async with limiter.slot("a.example", Budget(5), priority):
            starts.append(time.monotonic())

    async def stall():
        await asyncio.sleep(0.05)  # every fetch is now waiting out its spacing
        time.sleep(0.5)  # blocks the event loop past all of those waits

    await asyncio.gather(
        fetch("interactive"), fetch("interactive"), fetch("interactive"), fetch("bulk"), stall()
    )
    starts.sort()
    gaps = [later - earlier for earlier, later in zip(starts, starts[1:], strict=False)]
    assert all(gap >= 0.19 for gap in gaps), gaps


async def test_a_bulk_start_after_an_interactive_one_is_spaced():
    limiter = Limiter(max_concurrency=3, host_interval_s=0.2, interactive_reserved=1)
    async with limiter.slot("a.example", Budget(5), "interactive"):
        interactive_start = time.monotonic()
    async with limiter.slot("a.example", Budget(5), "bulk"):
        bulk_start = time.monotonic()
    assert bulk_start - interactive_start >= 0.19


async def test_a_timed_out_interactive_waiter_stops_blocking_bulk():
    limiter = Limiter(max_concurrency=2, host_interval_s=0, interactive_reserved=1)
    bulk_a = Holder(limiter, "a.example")
    interactive_1 = Holder(limiter, "i1.example", "interactive")
    for holder in (bulk_a, interactive_1):
        await holder.entered.wait()

    async def doomed():
        async with limiter.slot("i2.example", Budget(0.1), "interactive"):
            pass

    doomed_task = asyncio.create_task(doomed())
    await asyncio.sleep(0.02)
    bulk_b = Holder(limiter, "b.example")
    with pytest.raises(StageTimeout) as caught:
        await doomed_task
    assert caught.value.stage == "waiting for a slot"

    await bulk_a.finish()
    await asyncio.wait_for(bulk_b.entered.wait(), 1)  # no phantom interactive waiter
    await bulk_b.finish()
    await interactive_1.finish()


async def test_a_timed_out_or_cancelled_spacing_wait_leaves_the_host_startable():
    limiter = Limiter(max_concurrency=3, host_interval_s=0.3, interactive_reserved=1)
    async with limiter.slot("a.example", Budget(5), "interactive"):
        pass
    # holds a.example's start lock while it waits out the interval, then is cancelled
    sleeper = Holder(limiter, "a.example", "interactive")
    await settle()
    # queued behind the sleeper on the start lock, its budget runs out
    with pytest.raises(StageTimeout) as caught:
        async with limiter.slot("a.example", Budget(0.1), "interactive"):
            pass
    assert caught.value.stage == "waiting for host spacing"
    sleeper.task.cancel()
    with pytest.raises(asyncio.CancelledError):
        await sleeper.task
    assert not sleeper.entered.is_set()

    # neither left the start lock or a slot behind: three fetches to a.example all get in
    holders = [Holder(limiter, "a.example", p) for p in ("interactive", "bulk", "bulk")]
    for holder in holders:
        await asyncio.wait_for(holder.entered.wait(), 2)
    for holder in holders:
        await holder.finish()


async def test_an_interactive_spacing_wait_longer_than_the_budget_times_out_and_frees_its_slot():
    limiter = Limiter(max_concurrency=2, host_interval_s=10.0, interactive_reserved=1)
    async with limiter.slot("a.example", Budget(5)):
        pass
    started = time.monotonic()
    with pytest.raises(StageTimeout) as caught:
        async with limiter.slot("a.example", Budget(0.5), "interactive"):
            pass
    assert caught.value.stage == "waiting for host spacing"
    assert time.monotonic() - started < 0.4  # did not sleep the 0.5 s budget out

    holders = [
        Holder(limiter, "b.example", "interactive"),
        Holder(limiter, "c.example", "bulk"),
    ]
    for holder in holders:
        await asyncio.wait_for(holder.entered.wait(), 1)  # every slot is free again
    for holder in holders:
        await holder.finish()
