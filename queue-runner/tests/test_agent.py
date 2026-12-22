import json
import subprocess

import pytest

from fakes import queue
from queue_runner.agent import AgentError, CheckUnavailable, CodexAgent
from queue_runner.codex.container import SessionSpec, codex_config_toml, report_path, scratch_dir
from queue_runner.config import Config


def make_cfg(**extra):
    return Config(site_url="https://x.test", token="secret", image="img:1", **extra)


class FakeProc:
    def __init__(self, returncode=None):
        self.returncode = returncode
        self.killed = False

    def poll(self):
        return self.returncode

    def kill(self):
        self.killed = True
        self.returncode = -9

    def wait(self, timeout=None):
        return self.returncode


class Recorder:
    def __init__(self, proc=None, returncode=0, stdout="", stderr=""):
        self.proc = proc or FakeProc()
        self.popen_calls = []
        self.run_calls = []
        self.result = subprocess.CompletedProcess([], returncode, stdout, stderr)

    def popen(self, argv, **kwargs):
        self.popen_calls.append((argv, kwargs))
        return self.proc

    def run(self, argv, **kwargs):
        self.run_calls.append((argv, kwargs))
        return self.result


def make_spec(tmp_path, claims_queue=None):
    return SessionSpec(
        "1-author_facts", claims_queue or queue(lease_minutes=30), "secret", tmp_path
    )


def test_prepare_writes_config_into_the_codex_volume():
    rec = Recorder()
    CodexAgent(make_cfg(), popen=rec.popen, run=rec.run).prepare()

    argv, kwargs = rec.run_calls[0]
    assert argv[:4] == ["docker", "run", "--rm", "-i"]
    assert "queue-runner-codex:/home/agent/.codex" in argv
    assert "mcp_servers.admin" in kwargs["input"]
    script = argv[argv.index("-c") + 1]
    assert "cd /home/agent/.codex" in script
    assert "! -name auth.json" in script and "! -name 'auth*.lock'" in script
    assert "-mindepth 1 -maxdepth 1" in script and "rm -rf" in script
    assert script.rstrip().endswith("cat > config.toml")
    assert "rm -rf /home" not in script and "auth.json -" not in script
    assert "secret" not in " ".join(argv) + kwargs["input"]


def test_prepare_failure_raises_agent_error():
    rec = Recorder(returncode=1, stderr="no such image")
    with pytest.raises(AgentError, match="no such image"):
        CodexAgent(make_cfg(), popen=rec.popen, run=rec.run).prepare()


def test_start_launches_docker_with_token_only_in_env(tmp_path):
    rec = Recorder()
    session = CodexAgent(make_cfg(), popen=rec.popen, run=rec.run).start(make_spec(tmp_path))

    argv, kwargs = rec.popen_calls[0]
    assert argv[0] == "docker"
    assert "secret" not in " ".join(argv)
    assert kwargs["env"]["QUEUE_RUNNER_SITE_TOKEN"] == "secret"
    assert kwargs["stdin"] == subprocess.DEVNULL
    assert (tmp_path / "1-author_facts.jsonl").exists()
    assert (tmp_path / "1-author_facts.stderr").exists()
    assert scratch_dir(make_spec(tmp_path)).is_dir()
    assert session.session_id == "1-author_facts"
    assert session.queue_key == "author_facts"
    session.stop()


def test_start_wraps_launch_errors(tmp_path):
    def popen(*args, **kwargs):
        raise FileNotFoundError("docker")

    with pytest.raises(AgentError, match="docker"):
        CodexAgent(make_cfg(), popen=popen, run=Recorder().run).start(make_spec(tmp_path))


def test_poll_is_none_while_running_then_parses_the_session(tmp_path):
    rec = Recorder()
    spec = make_spec(tmp_path)
    session = CodexAgent(make_cfg(), popen=rec.popen, run=rec.run).start(spec)
    assert session.poll() is None

    (tmp_path / "1-author_facts.jsonl").write_text(
        json.dumps({"type": "turn.completed", "usage": {"input_tokens": 7}}) + "\n"
    )
    report_path(spec).write_text(
        json.dumps(
            {
                "queue": "author_facts",
                "claimed": 1,
                "finished": 1,
                "skipped": 0,
                "unfinished": 0,
                "note": "",
            }
        )
    )
    rec.proc.returncode = 0

    outcome = session.poll()

    assert not outcome.failed and outcome.input_tokens == 7 and outcome.report.claimed == 1


def test_deadline_kills_and_fails_the_session(tmp_path):
    now = [0.0]
    rec = Recorder(stdout="abc123\n")
    cfg = make_cfg(claims={"author_facts": 2})
    agent = CodexAgent(cfg, popen=rec.popen, run=rec.run, monotonic=lambda: now[0])
    session = agent.start(make_spec(tmp_path))

    now[0] = (30 * 2 + 10) * 60 - 1
    assert session.poll() is None
    now[0] = (30 * 2 + 10) * 60 + 1
    outcome = session.poll()

    assert rec.proc.killed
    assert outcome.failed and "timed out" in outcome.error
    ps_argv = rec.run_calls[0][0]
    assert "label=queue-runner.session=1-author_facts" in " ".join(ps_argv)
    assert ["docker", "rm", "-f", "abc123"] in [c[0] for c in rec.run_calls]


def test_stop_kills_and_removes_the_container(tmp_path):
    rec = Recorder(stdout="abc123\n")
    session = CodexAgent(make_cfg(), popen=rec.popen, run=rec.run).start(make_spec(tmp_path))

    session.stop()

    assert rec.proc.killed
    assert ["docker", "rm", "-f", "abc123"] in [c[0] for c in rec.run_calls]


def test_nonzero_exit_fails_even_with_a_report(tmp_path):
    rec = Recorder()
    spec = make_spec(tmp_path)
    session = CodexAgent(make_cfg(), popen=rec.popen, run=rec.run).start(spec)
    (tmp_path / "1-author_facts.jsonl").write_text(json.dumps({"type": "turn.completed"}) + "\n")
    report_path(spec).write_text(
        json.dumps(
            {"queue": "q", "claimed": 1, "finished": 1, "skipped": 0, "unfinished": 0, "note": ""}
        )
    )
    (tmp_path / "1-author_facts.stderr").write_text("docker: out of memory\n")
    rec.proc.returncode = 137

    outcome = session.poll()

    assert outcome.failed and "137" in outcome.error and "out of memory" in outcome.error


def test_cleanup_filters_on_the_run_folder(tmp_path):
    rec = Recorder(stdout="")
    session = CodexAgent(make_cfg(), popen=rec.popen, run=rec.run).start(make_spec(tmp_path))

    session.stop()

    ps = " ".join(rec.run_calls[0][0])
    assert f"label=queue-runner.run={tmp_path.name}" in ps


def check_output(config_hash, names=("auth.json",), parents=()):
    rows = "".join(f"E\0{n}\0f\0{5}\0" for n in names) + "".join(f"P\0./{p}\0" for p in parents)
    return f"{config_hash}  config.toml\n{rows}OK\0"


def prepared_agent(rec):
    agent = CodexAgent(make_cfg(), popen=rec.popen, run=rec.run)
    agent.prepare()
    rec.run_calls.clear()
    return agent


def test_check_runs_a_tokenless_container_mounting_only_the_codex_volume():
    import hashlib

    rec = Recorder(stdout="")
    agent = prepared_agent(rec)
    good = hashlib.sha256(codex_config_toml(make_cfg()).encode()).hexdigest()
    rec.result = subprocess.CompletedProcess([], 0, check_output(good), "")

    assert agent.check() == []

    argv, _ = rec.run_calls[0]
    assert argv[:3] == ["docker", "run", "--rm"]
    assert "--name" in argv and argv[argv.index("--name") + 1].startswith("queue-runner-check-")
    assert [argv[i + 1] for i, a in enumerate(argv) if a == "-v"] == [
        "queue-runner-codex:/home/agent/.codex:ro"
    ]
    assert argv[argv.index("--network") + 1] == "none"
    assert "-e" not in argv and "secret" not in " ".join(argv)
    assert "img:1" in argv
    script = argv[argv.index("-c") + 1]
    assert "sha256sum" in script and "rm" not in script.split()


def test_check_reports_a_changed_config_and_a_planted_file():
    rec = Recorder()
    agent = prepared_agent(rec)
    rec.result = subprocess.CompletedProcess([], 0, check_output("f" * 64, ["skills"]), "")

    assert agent.check() == ["config.toml changed", "skills appeared"]


def test_check_names_are_unique_per_call():
    rec = Recorder()
    agent = prepared_agent(rec)
    rec.result = subprocess.CompletedProcess([], 0, check_output("f" * 64), "")
    agent.check()
    agent.check()

    names = [a[0][a[0].index("--name") + 1] for a in rec.run_calls]
    assert len(set(names)) == 2


def test_check_before_prepare_is_unavailable():
    agent = CodexAgent(make_cfg(), popen=Recorder().popen, run=Recorder().run)

    with pytest.raises(CheckUnavailable):
        agent.check()


@pytest.mark.parametrize("returncode", [1, 125])
def test_check_docker_failure_is_unavailable(returncode):
    rec = Recorder()
    agent = prepared_agent(rec)
    rec.result = subprocess.CompletedProcess([], returncode, "", "docker broke")

    with pytest.raises(CheckUnavailable, match="docker broke"):
        agent.check()


def test_check_unreadable_listing_is_tampering_not_unavailable():
    rec = Recorder()
    agent = prepared_agent(rec)
    rec.result = subprocess.CompletedProcess([], 0, "nonsense", "")

    [problem] = agent.check()

    assert problem.startswith("Codex home could not be listed")


def test_check_oserror_is_unavailable():
    rec = Recorder()
    agent = prepared_agent(rec)

    def boom(*a, **k):
        raise FileNotFoundError("docker")

    agent._run = boom
    with pytest.raises(CheckUnavailable):
        agent.check()
