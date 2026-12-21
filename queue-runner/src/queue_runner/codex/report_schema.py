"""Where the report schema lives, so the runner can copy it into a session's scratch folder."""

from pathlib import Path

REPORT_SCHEMA_PATH = Path(__file__).with_name("report_schema.json")
