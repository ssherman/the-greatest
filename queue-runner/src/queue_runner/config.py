"""Runner configuration, read from a TOML file only its owner may read (it holds the site token)."""

from __future__ import annotations

import tomllib
from dataclasses import dataclass, field
from pathlib import Path

CLAIMS_RANGE = (1, 5)


class ConfigError(Exception):
    """The config file is missing, too open, or holds an unusable value."""


def _default_run_root() -> Path:
    return Path.home() / "queue-runner" / "runs"


@dataclass(frozen=True)
class Config:
    site_url: str
    token: str
    image: str
    concurrency: int = 4
    usage_threshold: float = 80.0
    default_claims: int = 1
    claims: dict[str, int] = field(default_factory=dict)
    model: str = "gpt-6.3-astra"
    reasoning_effort: str = "high"
    codex_home_volume: str = "queue-runner-codex"
    memory: str = "4g"
    cpus: float = 2.0
    pids_limit: int = 512
    run_root: Path = field(default_factory=_default_run_root)
    watch_interval_s: int = 600


def _in_claims_range(value) -> bool:
    return (
        isinstance(value, int)
        and not isinstance(value, bool)
        and CLAIMS_RANGE[0] <= value <= CLAIMS_RANGE[1]
    )


def _positive(name: str, value, kind=int) -> None:
    if isinstance(value, bool) or not isinstance(value, kind) or value <= 0:
        raise ConfigError(f"{name} must be a positive number, got {value!r}")


def load_config(path: Path) -> Config:
    path = Path(path)
    try:
        mode = path.stat().st_mode
    except FileNotFoundError:
        raise ConfigError(f"config file not found: {path}") from None
    if mode & 0o077:
        raise ConfigError(
            f"{path} has permissions {mode & 0o777:03o}; it holds the site token, "
            f"run: chmod 600 {path}"
        )
    try:
        raw = tomllib.loads(path.read_text())
    except tomllib.TOMLDecodeError as error:
        raise ConfigError(f"{path} is not valid TOML: {error}") from error

    for required in ("site_url", "token", "image"):
        value = raw.get(required)
        if not isinstance(value, str) or not value.strip():
            raise ConfigError(f"{required} is required in {path}")

    claims = raw.get("claims", {})
    if not isinstance(claims, dict) or not all(_in_claims_range(v) for v in claims.values()):
        raise ConfigError(f"claims values must be integers 1 to 5, got {claims!r}")

    if "run_root" in raw:
        raw["run_root"] = Path(raw["run_root"]).expanduser()
    unknown = set(raw) - set(Config.__dataclass_fields__)
    if unknown:
        raise ConfigError(f"unknown config keys: {', '.join(sorted(unknown))}")

    config = Config(**{**raw, "claims": dict(claims)})

    if not _in_claims_range(config.default_claims):
        raise ConfigError(
            f"default_claims must be an integer 1 to 5, got {config.default_claims!r}"
        )
    _positive("concurrency", config.concurrency)
    _positive("pids_limit", config.pids_limit)
    _positive("watch_interval_s", config.watch_interval_s)
    _positive("cpus", config.cpus, (int, float))
    usage = config.usage_threshold
    if isinstance(usage, bool) or not isinstance(usage, int | float) or not 0 < usage < 100:
        raise ConfigError(f"usage_threshold must be above 0 and below 100, got {usage!r}")
    return Config(
        **{**config.__dict__, "usage_threshold": float(usage), "cpus": float(config.cpus)}
    )
