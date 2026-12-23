"""The live status table, drawn with rich. Construction-tested only."""

from __future__ import annotations

from rich.console import Console, Group
from rich.live import Live
from rich.table import Table
from rich.text import Text

from queue_runner.runner import RunState
from queue_runner.summary import local_time


class RichDisplay:
    def __init__(self, console: Console | None = None, threshold: float | None = None):
        self._console = console or Console()
        self._threshold = threshold
        self._live = Live(console=self._console, auto_refresh=False)

    def __enter__(self) -> RichDisplay:
        self._live.start()
        return self

    def __exit__(self, *exc) -> None:
        self._live.stop()

    def update(self, state: RunState) -> None:
        self._live.update(self._render(state), refresh=True)

    def message(self, text: str) -> None:
        # Plain text: messages carry agent text, URLs and error strings, and rich would read
        # "[...]" as markup (dropping it, or raising MarkupError on a stray "[/]").
        self._console.print(text, markup=False, emoji=False, highlight=False)

    def _render(self, state: RunState) -> Group:
        usage = state.usage
        header = "Codex weekly usage unknown"
        if usage:
            header = f"Codex weekly {usage.used_percent:.0f}% used"
            if usage.resets_at:
                header += f", resets {local_time(usage.resets_at)}"
            if self._threshold is not None:
                header += f" · stops at {self._threshold:.0f}%"
        table = Table(show_header=False, box=None)
        for queue in state.queues:
            running = sum(1 for _, key in state.running if key == queue.key)
            note = state.dropped.get(queue.key)
            table.add_row(
                queue.label,
                f"{queue.waiting} waiting" if queue.waiting else "",
                f"{running} running" if running else "",
                f"dropped: {note}" if note else "",
            )
        totals = (
            f"Finished {state.finished} · skipped to a person {state.skipped} "
            f"· failed {state.failed}"
        )
        return Group(Text(header), table, Text(totals))
