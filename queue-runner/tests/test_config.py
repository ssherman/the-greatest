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


def test_config_repr_hides_token(config_file):
    assert "secret" not in repr(load_config(config_file(BASE)))


def test_load_config_rejects_unknown_key(config_file):
    with pytest.raises(ConfigError, match="unknown"):
        load_config(config_file(BASE + "bogus = 1\n"))


def test_load_config_expands_run_root(config_file):
    config = load_config(config_file(BASE + 'run_root = "~/runs-x"\n'))
    assert config.run_root == Path.home() / "runs-x"


def test_load_config_rejects_non_positive_concurrency(config_file):
    with pytest.raises(ConfigError, match="concurrency"):
        load_config(config_file(BASE + "concurrency = 0\n"))


def test_load_config_rejects_wrong_typed_string_field(config_file):
    with pytest.raises(ConfigError, match="model"):
        load_config(config_file(BASE + "model = 5\n"))


def test_load_config_rejects_wrong_typed_run_root(config_file):
    with pytest.raises(ConfigError, match="run_root"):
        load_config(config_file(BASE + "run_root = 5\n"))


def test_load_config_rejects_directory(tmp_path):
    tmp_path.chmod(0o700)
    with pytest.raises(ConfigError, match="regular file"):
        load_config(tmp_path)


@pytest.mark.parametrize(
    "url",
    [
        "books.example.test",
        "ftp://books.example.test",
        "http://books.example.test",
        "https://",
        "https://books.example.test/api",
        "https://books.example.test/?a=1",
        "https://user:pw@books.example.test",
        "https://books.example.test:bad",
    ],
)
def test_load_config_rejects_bad_site_urls(config_file, url):
    body = BASE.replace("https://books.example.test", url)
    with pytest.raises(ConfigError, match="site_url"):
        load_config(config_file(body))


@pytest.mark.parametrize(
    "url", ["https://books.example.test/", "https://books.example.test", "http://localhost:3000"]
)
def test_load_config_accepts_good_site_urls(config_file, url):
    body = BASE.replace("https://books.example.test", url)
    assert load_config(config_file(body)).site_url == url
