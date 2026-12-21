import stat
from pathlib import Path

from queue_runner.codex.container import (
    SessionSpec,
    codex_config_toml,
    prepare_scratch,
    session_argv,
    session_env,
)
from queue_runner.config import Config
from queue_runner.site import QueueInfo


def make_cfg(**extra):
    return Config(
        site_url="https://thegreatestbooks.org/", token="secret-token", image="img:1", **extra
    )


def make_spec(tmp_path):
    queue = QueueInfo("author_facts", "Author facts", 3, 30, 1, "Do the queue.")
    return SessionSpec("s1", queue, "secret-token", tmp_path)


def test_session_argv_isolates_the_session(tmp_path):
    argv = session_argv(make_cfg(), make_spec(tmp_path))
    joined = " ".join(argv)

    assert argv[:3] == ["docker", "run", "--rm"]
    assert "--memory 4g" in joined
    assert "--cpus 2.0" in joined
    assert "--pids-limit 512" in joined
    assert "--label queue-runner.session=s1" in joined
    mounts = [argv[i + 1] for i, a in enumerate(argv) if a == "-v"]
    assert mounts == [
        "queue-runner-codex:/home/agent/.codex",
        f"{tmp_path}/s1-scratch:/work",
    ]
    envs = [argv[i + 1] for i, a in enumerate(argv) if a == "-e"]
    assert envs == ["QUEUE_RUNNER_SITE_TOKEN"]
    image = argv.index("img:1")
    assert argv[image + 1 : image + 5] == ["codex", "exec", "--json", "--skip-git-repo-check"]
    assert "--dangerously-bypass-approvals-and-sandbox" in argv
    assert argv[argv.index("-m") + 1] == "gpt-6.3-astra"
    assert 'model_reasoning_effort="high"' in argv
    assert argv[argv.index("--output-schema") + 1] == "/work/report_schema.json"
    assert argv[argv.index("-o") + 1] == "/work/report.json"
    assert argv[-1] == "Do the queue."


def test_session_argv_never_carries_the_token(tmp_path):
    argv = session_argv(make_cfg(), make_spec(tmp_path))

    assert "secret-token" not in " ".join(argv)
    assert session_env(make_spec(tmp_path))["QUEUE_RUNNER_SITE_TOKEN"] == "secret-token"


def test_prepare_scratch_is_writable_by_the_container_user(tmp_path):
    scratch = prepare_scratch(make_spec(tmp_path))

    assert scratch == Path(tmp_path) / "s1-scratch"
    assert stat.S_IMODE(scratch.stat().st_mode) == 0o777
    assert (scratch / "report_schema.json").exists()


def test_codex_config_toml_has_mcp_and_no_subagents():
    text = codex_config_toml(make_cfg())

    assert 'url = "https://thegreatestbooks.org/api/mcp/admin"' in text
    assert 'bearer_token_env_var = "QUEUE_RUNNER_SITE_TOKEN"' in text
    assert "[mcp_servers.admin]" in text
    assert "multi_agent_v2 = false" in text
    assert "enabled = false" in text
    assert "multi_agent =" not in text
