from pathlib import Path

import pytest

from queue_runner.config import ConfigError, load_config

BASE = 'site_url = "https://books.example.test"\ntoken = "secret"\nimage = "codex-runner:1"\n'


def test_load_config_rejects_world_readable(config_file):
    with pytest.raises(ConfigError, match="permissions"):
        load_config(config_file(BASE, mode=0o644))


def test_load_config_rejects_group_readable(config_file):
    with pytest.raises(ConfigError, match="permissions"):
        load_config(config_file(BASE, mode=0o640))


def test_load_config_defaults(config_file):
    config = load_config(config_file(BASE))
    assert config.concurrency == 4
    assert config.usage_threshold == 80.0
    assert config.default_claims == 1
    assert config.claims == {}
    assert config.model == "gpt-6.3-astra"
    assert config.reasoning_effort == "high"
    assert config.codex_home_volume == "queue-runner-codex"
    assert config.run_root == Path.home() / "queue-runner" / "runs"
    assert config.watch_interval_s == 600


def test_load_config_overrides(config_file):
    body = BASE + "concurrency = 2\nusage_threshold = 60\n[claims]\norigin = 3\n"
    config = load_config(config_file(body))
    assert (config.concurrency, config.usage_threshold, config.claims) == (2, 60.0, {"origin": 3})


def test_load_config_rejects_claims_out_of_range(config_file):
    with pytest.raises(ConfigError, match="claims"):
        load_config(config_file(BASE + "[claims]\norigin = 6\n"))


def test_load_config_rejects_default_claims_out_of_range(config_file):
    with pytest.raises(ConfigError, match="default_claims"):
        load_config(config_file(BASE + "default_claims = 0\n"))


def test_load_config_rejects_missing_token(config_file):
    with pytest.raises(ConfigError, match="token"):
        load_config(config_file('site_url = "https://x.test"\nimage = "i"\n'))


def test_load_config_rejects_threshold_out_of_range(config_file):
    with pytest.raises(ConfigError, match="usage_threshold"):
        load_config(config_file(BASE + "usage_threshold = 100\n"))


def test_load_config_rejects_missing_file(tmp_path):
    with pytest.raises(ConfigError, match="not found"):
        load_config(tmp_path / "nope.toml")
