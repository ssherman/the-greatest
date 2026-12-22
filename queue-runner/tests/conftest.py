import pytest


@pytest.fixture
def config_file(tmp_path):
    """Write a config.toml with owner-only permissions and return its path."""

    def write(body: str = "", mode: int = 0o600):
        path = tmp_path / "config.toml"
        path.write_text(body)
        path.chmod(mode)
        return path

    return write
