import json

from fakes import FakeAgent, FakeSession, FakeSite, ok, queue
from queue_runner.codex.container import events_path
from queue_runner.follow import EventTail, Follower, describe
from test_runner import make


def item(**fields):
    return {"type": "item.completed", "item": fields}


def write(path, *events, partial=""):
    with open(path, "a") as handle:
        for event in events:
            handle.write(json.dumps(event) + "\n")
        handle.write(partial)


def test_event_tail_reads_only_complete_new_lines(tmp_path):
    path = tmp_path / "s.jsonl"
    tail = EventTail(path)
    assert tail.read_new() == []  # no file yet

    write(path, {"type": "turn.started"}, partial='{"type": "turn.com')
    assert tail.read_new() == [{"type": "turn.started"}]  # the unfinished line waits

    write(path, partial='pleted"}\n')  # the writer finishes that line
    assert tail.read_new() == [{"type": "turn.completed"}]
    assert tail.read_new() == []


def test_event_tail_skips_lines_that_are_not_json(tmp_path):
    path = tmp_path / "s.jsonl"
    path.write_text('not json\n{"type": "a"}\n[1]\n')
    assert EventTail(path).read_new() == [{"type": "a"}]


def test_describe_agent_message():
    assert describe(item(type="agent_message", text="Checking  the\nfirst book.")) == (
        "💬 Checking the first book."
    )
    assert describe(item(type="agent_message", text="  ")) is None


def test_describe_tool_call_shows_arguments_without_the_lease_token():
    line = describe(
        item(
            type="mcp_tool_call",
            tool="resolve_correction",
            arguments={"id": 10007, "lease_token": "secret-lease", "note": "Fixed origin"},
            status="completed",
        )
    )
    assert line == "🔧 resolve_correction(id=10007 note=Fixed origin)"
    assert "secret-lease" not in line


def test_nested_lease_tokens_are_left_out_too():
    line = describe(
        item(
            type="mcp_tool_call",
            tool="x",
            arguments={"batch": [{"id": 1, "lease_token": "nested-lease"}]},
            status="completed",
        )
    )
    assert "nested-lease" not in line and '"id": 1' in line


def test_describe_failed_tool_call_shows_the_problem():
    problem = {"status": 503, "detail": "The page fetcher is unavailable"}
    line = describe(
        item(
            type="mcp_tool_call",
            tool="fetch_page",
            arguments={"url": "https://example.com/a"},
            status="failed",
            result={"content": [{"type": "text", "text": json.dumps(problem)}]},
        )
    )
    assert line.endswith("✗ failed: 503 The page fetcher is unavailable")


def test_describe_web_search_and_page_open():
    assert describe(item(type="web_search", query="Fools Gold Maro Douka", action={})) == (
        "🔎 Fools Gold Maro Douka"
    )
    opened = item(
        type="web_search", query="x", action={"type": "open_page", "url": "https://a.test/b"}
    )
    assert describe(opened) == "🌐 open https://a.test/b"


def test_describe_failures_and_skips_noise():
    failed = {"type": "turn.failed", "error": {"message": "You've hit your usage limit"}}
    assert describe(failed) == "⚠ turn failed: You've hit your usage limit"
    assert describe({"type": "error", "message": "stream disconnected"}) == "⚠ stream disconnected"
    assert describe({"type": "turn.completed", "usage": {"input_tokens": 5}}) is None
    assert describe(item(type="error", message="deprecated", severity="warning")) is None
    assert describe(item(type="tool_call", tool="exec")) is None


def test_long_messages_are_clipped():
    line = describe(item(type="agent_message", text="x" * 1000))
    assert len(line) <= 2 + 400 and line.endswith("…")


def test_follower_prefixes_each_line_with_the_session(tmp_path):
    lines = []
    follower = Follower(lines.append)
    path = tmp_path / "1-corrections.jsonl"
    write(path, item(type="agent_message", text="Claiming ten corrections."))
    follower.flush("1-corrections", path)
    claim = item(
        type="mcp_tool_call", tool="claim_corrections", arguments={"limit": 10}, status="completed"
    )
    write(path, claim)
    follower.flush("1-corrections", path)
    assert lines == [
        f"{'1-corrections':<20}  💬 Claiming ten corrections.",
        f"{'1-corrections':<20}  🔧 claim_corrections(limit=10)",
    ]


def test_follower_skips_events_it_cannot_read(tmp_path):
    lines = []
    follower = Follower(lines.append)
    path = tmp_path / "1-a.jsonl"
    write(
        path,
        {"type": "turn.failed", "error": "boom"},
        {"type": "item.completed", "item": "not a dict"},
        item(type="web_search", action="not a dict"),
        item(type="mcp_tool_call", tool="t", status="failed", result="not a dict"),
        item(type="agent_message", text="Still here."),
    )
    follower.flush("1-a", path)  # must not raise
    assert lines[-1].endswith("💬 Still here.")


class WritingSession(FakeSession):
    """Writes one event while it runs and one more just before it reports done."""

    def poll(self):
        result = super().poll()
        if result is not None:
            write(events_path(self.spec), item(type="agent_message", text="Done with the batch."))
        return result


class WritingAgent(FakeAgent):
    def start(self, spec):
        session = super().start(spec)
        spec.run_dir.mkdir(parents=True, exist_ok=True)
        write(events_path(spec), item(type="agent_message", text="Starting the batch."))
        wrapped = WritingSession(spec, session._outcome, 1)
        self.sessions[-1] = wrapped
        return wrapped


def test_runner_follow_prints_what_each_session_does(tmp_path):
    site = FakeSite([[queue("a", waiting=1)], [queue("a", waiting=0)]])
    agent = WritingAgent(outcomes={"a": [ok(key="a")]})
    runner, _, display = make(tmp_path, site, agent, follow=True)

    runner.run(watch=False)

    followed = [m for m in display.messages if m.startswith("1-a ")]
    assert [m.split("  ", 1)[1].strip() for m in followed] == [
        "💬 Starting the batch.",
        "💬 Done with the batch.",
    ]


def test_runner_without_follow_prints_no_agent_lines(tmp_path):
    site = FakeSite([[queue("a", waiting=1)], [queue("a", waiting=0)]])
    agent = WritingAgent(outcomes={"a": [ok(key="a")]})
    runner, _, display = make(tmp_path, site, agent)

    runner.run(watch=False)

    assert not [m for m in display.messages if m.startswith("1-a ")]


def test_rich_display_prints_agent_text_verbatim():
    from io import StringIO

    from rich.console import Console

    from queue_runner.display import RichDisplay

    buffer = StringIO()
    display = RichDisplay(Console(file=buffer, width=200))
    display.message("see [link](https://a.test/?q=[c]) [/] [x] :smile:")  # must not raise
    assert "see [link](https://a.test/?q=[c]) [/] [x] :smile:" in buffer.getvalue()
