import stat
import tomllib
from pathlib import Path

import pytest

from queue_runner.codex.container import (
    WATCHED_NAMES,
    ListingError,
    SessionSpec,
    codex_config_toml,
    codex_overrides,
    integrity_problems,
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
    assert f"--label queue-runner.run={tmp_path.name}" in joined
    mounts = [argv[i + 1] for i, a in enumerate(argv) if a == "-v"]
    home = "/home/agent/.codex"
    assert mounts == [
        "queue-runner-codex:/home/agent/.codex",
        f"/dev/null:{home}/AGENTS.md:ro",
        f"/dev/null:{home}/AGENTS.override.md:ro",
        f"/dev/null:{home}/models_cache.json:ro",
        f"{tmp_path}/s1-scratch:/work",
    ]
    tmpfs = [argv[i + 1] for i, a in enumerate(argv) if a == "--mount"]
    assert tmpfs == [
        f"type=tmpfs,dst={home}/{name},tmpfs-size=1k,readonly"
        for name in ("skills", "prompts", "rules", "hooks", "plugins", "memories")
    ]
    assert "features.apps=false" in argv
    envs = [argv[i + 1] for i, a in enumerate(argv) if a == "-e"]
    assert envs == ["QUEUE_RUNNER_SITE_TOKEN"]
    image = argv.index("img:1")
    assert argv[image + 1 : image + 5] == ["sh", "-c", 'umask 000; exec "$@"', "sh"]
    assert argv[image + 5 : image + 9] == ["codex", "exec", "--json", "--skip-git-repo-check"]
    for flag in ("--ephemeral", "--ignore-rules", "--no-subagents"):
        assert flag in argv
    assert "--dangerously-bypass-approvals-and-sandbox" in argv
    assert argv[argv.index("-m") + 1] == "gpt-6.3-astra"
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


def test_session_spec_repr_hides_the_token(tmp_path):
    assert "secret-token" not in repr(make_spec(tmp_path))


def test_codex_config_toml_has_mcp_and_no_subagents():
    parsed = tomllib.loads(codex_config_toml(make_cfg()))

    assert parsed["features"] == {
        "multi_agent_v2": False, "memories": False, "hooks": False, "plugins": False,
        "apps": False,
    }  # fmt: skip
    assert parsed["agents"] == {"enabled": False}
    assert parsed["mcp_servers"]["admin"] == {
        "url": "https://thegreatestbooks.org/api/mcp/admin",
        "bearer_token_env_var": "QUEUE_RUNNER_SITE_TOKEN",
        "default_tools_approval_mode": "approve",
    }


def test_codex_config_toml_carries_the_reasoning_effort():
    parsed = tomllib.loads(codex_config_toml(make_cfg(reasoning_effort="medium")))

    assert parsed["model_reasoning_effort"] == "medium"


def test_codex_config_toml_escapes_the_site_url():
    cfg = Config(site_url='https://x.test/"\nevil = 1', token="t", image="i")

    parsed = tomllib.loads(codex_config_toml(cfg))

    assert set(parsed) == {
        "model_reasoning_effort", "check_for_update_on_startup", "features", "agents", "mcp_servers"
    }  # fmt: skip


def overrides_by_key(cfg):
    return dict(item.split("=", 1) for item in codex_overrides(cfg))


def test_session_argv_ignores_the_shared_config_and_passes_every_setting(tmp_path):
    cfg = make_cfg()
    argv = session_argv(cfg, make_spec(tmp_path))

    assert "--ignore-user-config" in argv
    codex = argv.index("codex")
    passed = [argv[i + 1] for i, a in enumerate(argv) if a == "-c" and i > codex]
    assert passed == codex_overrides(cfg)
    assert argv.index("--ignore-user-config") < argv.index("-m")
    assert set(overrides_by_key(cfg)) == {
        "model_reasoning_effort",
        "features.multi_agent_v2",
        "features.memories",
        "features.hooks",
        "features.plugins",
        "features.apps",
        "agents.enabled",
        "check_for_update_on_startup",
        "mcp_servers.admin.url",
        "mcp_servers.admin.bearer_token_env_var",
        "mcp_servers.admin.default_tools_approval_mode",
    }
    assert "secret-token" not in " ".join(argv)


def test_overrides_are_valid_toml_with_the_expected_values():
    cfg = make_cfg(reasoning_effort="medium")
    for item in codex_overrides(cfg):
        assert len(tomllib.loads(item)) == 1
    parsed = tomllib.loads("\n".join(codex_overrides(cfg)))

    assert parsed["model_reasoning_effort"] == "medium"
    assert parsed["features"] == {
        "multi_agent_v2": False, "memories": False, "hooks": False, "plugins": False, "apps": False
    }  # fmt: skip
    assert parsed["agents"] == {"enabled": False}
    assert parsed["check_for_update_on_startup"] is False
    assert parsed["mcp_servers"]["admin"]["url"] == "https://thegreatestbooks.org/api/mcp/admin"
    assert parsed["mcp_servers"]["admin"]["bearer_token_env_var"] == "QUEUE_RUNNER_SITE_TOKEN"
    assert parsed["mcp_servers"]["admin"]["default_tools_approval_mode"] == "approve"


def test_override_values_escape_hostile_text():
    cfg = Config(site_url='https://x.test/"\nevil = 1', token="t", image="i")

    for item in codex_overrides(cfg):
        assert len(tomllib.loads(item)) == 1


def test_codex_config_toml_turns_off_update_checks():
    assert tomllib.loads(codex_config_toml(make_cfg()))["check_for_update_on_startup"] is False


GOOD = "a" * 64


def output(entries=(("auth.json", "f", 100),), parents=(), config=f"{GOOD}  config.toml", ok=True):
    rows = "".join(f"E\0{n}\0{k}\0{z}\0" for n, k, z in entries)
    rows += "".join(f"P\0./{p}\0" for p in parents)
    return f"{config}\n{rows}" + ("OK\0" if ok else "")


def test_integrity_passes_on_the_expected_hash_and_only_unwatched_names():
    entries = (("auth.json", "f", 9), ("auth.lock", "f", 0), ("logs_2.sqlite", "f", 5))

    assert integrity_problems(output(entries), GOOD) == []


def test_integrity_accepts_empty_placeholders():
    entries = [(n, "f", 0) for n in ("AGENTS.md", "AGENTS.override.md")]
    entries += [(n, "d", 4096) for n in ("skills", "prompts", "rules", "hooks", "plugins")]
    entries += [("memories", "d", 4096), ("AGENTS.md", "c", 0)]

    assert integrity_problems(output(entries), GOOD) == []


def test_integrity_fails_on_a_changed_config():
    assert integrity_problems(output(config=f"{'b' * 64}  config.toml"), GOOD) == [
        "config.toml changed"
    ]


def test_integrity_fails_on_a_missing_config():
    assert integrity_problems(output(config="MISSING"), GOOD) == ["config.toml is missing"]


@pytest.mark.parametrize("name", sorted(WATCHED_NAMES))
def test_integrity_fails_on_each_watched_name_with_content(name):
    is_dir = name in ("skills", "prompts", "rules", "hooks", "plugins", "memories")
    entry = (name, "d", 4096) if is_dir else (name, "f", 12)
    parents = [name] if is_dir else []

    assert integrity_problems(output([entry], parents), GOOD) == [f"{name} appeared"]


def test_integrity_fails_on_a_non_empty_file_where_a_directory_belongs():
    assert integrity_problems(output([("skills", "f", 3)]), GOOD) == ["skills appeared"]


def test_integrity_fails_on_a_symlink_placeholder():
    assert integrity_problems(output([("AGENTS.md", "l", 9)]), GOOD) == ["AGENTS.md appeared"]


@pytest.mark.parametrize(
    "name", ["memories_1.sqlite", "memories_12.sqlite-wal", "memories_3.sqlite-shm"]
)
def test_integrity_accepts_codexs_own_memories_state_store(name):
    assert integrity_problems(output([(name, "f", 4096)]), GOOD) == []


@pytest.mark.parametrize(
    "name",
    [
        "memories_1.sqlite.bak",
        "Memories_1.sqlite",
        "memories_x.sqlite",
        "memories_1.sqlite-journal",
    ],
)
def test_integrity_fails_on_lookalikes_of_the_memories_state_store(name):
    assert integrity_problems(output([(name, "f", 4096)]), GOOD) == [f"{name} appeared"]


def test_integrity_handles_names_with_newlines_and_tabs():
    assert integrity_problems(output([("a\nskills\tb", "f", 3), ("x\n", "d", 1)]), GOOD) == []
    assert integrity_problems(output([("AGENTS.md\n", "f", 3)]), GOOD) == []
    assert integrity_problems(output([("memory\nx", "f", 3)]), GOOD) == ["memory\nx appeared"]


@pytest.mark.parametrize("name", ["memories", "memory", "Memory_summary.md", "MEMORIES"])
def test_integrity_fails_on_anything_named_memor_with_content(name):
    assert integrity_problems(output([(name, "f", 4)]), GOOD) == [f"{name} appeared"]


def test_integrity_reports_every_problem():
    entries = [("skills", "d", 4096), ("AGENTS.md", "f", 3)]
    text = output(entries, ["skills"], config=f"{'c' * 64}  config.toml")

    assert integrity_problems(text, GOOD) == [
        "config.toml changed", "AGENTS.md appeared", "skills appeared"
    ]  # fmt: skip


@pytest.mark.parametrize(
    "text",
    [
        "",
        "garbage",
        f"{GOOD}  config.toml\nE\0skills\0d\0",  # no OK: the listing failed part way
        f"{GOOD}  config.toml\nE\0skills\0OK\0",  # a truncated record
        f"{GOOD}  config.toml\nZ\0x\0OK\0",
        f"{GOOD}  config.toml\n",  # header only: no records and no OK marker
        output([("x", "f", "big")]),
    ],
)
def test_integrity_rejects_an_incomplete_listing(text):
    with pytest.raises(ListingError):
        integrity_problems(text, GOOD)
