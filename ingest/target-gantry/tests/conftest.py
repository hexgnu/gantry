"""Shared fixtures: a real bin/mcp binary, a temp gantry schema, and a canned
Singer stream modeled on tap-onevizion's output (SCHEMA with key_properties,
RECORDs shaped like trackor rows, STATE with bookmarks)."""

import json
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[3]
BIN_MCP = REPO_ROOT / "_build" / "default" / "bin" / "mcp" / "main.exe"

CALLER_IDENTITY = "ingest-test"

GANTRY_SCHEMA = {
    "schema_version": "test",
    "attributes": [
        {"attribute": "F_NOTE", "value_kind": "string"},
        {"attribute": "CLEARANCE_FT", "value_kind": "number"},
        {"attribute": "F_FLAG", "value_kind": "boolean"},
        {"attribute": "IS_DELETED", "value_kind": "boolean"},
    ],
    "caller_channels": [{"caller_identity": CALLER_IDENTITY, "max_provenance_class": "attested"}],
}


@dataclass(frozen=True)
class Workspace:
    tmp_path: Path
    gantry_bin: Path
    schema_path: Path
    log_path: Path

    def make_config(self, streams: dict, **overrides) -> Path:
        config = {
            "gantry_bin": str(self.gantry_bin),
            "gantry_log": str(self.log_path),
            "gantry_schema": str(self.schema_path),
            "caller_identity": CALLER_IDENTITY,
            "streams": streams,
            **overrides,
        }
        config_path = self.tmp_path / "target-config.json"
        config_path.write_text(json.dumps(config), encoding="utf-8")
        return config_path

    def log_lines(self) -> list[str]:
        if not self.log_path.exists():
            return []
        return self.log_path.read_text(encoding="utf-8").splitlines()


@pytest.fixture(scope="session")
def gantry_bin() -> Path:
    if not BIN_MCP.exists():
        subprocess.run(
            ["sh", "-c", 'eval "$(opam env)" && dune build bin/mcp/main.exe'],
            cwd=REPO_ROOT,
            check=True,
        )
    return BIN_MCP


@pytest.fixture
def workspace(tmp_path: Path, gantry_bin: Path) -> Workspace:
    schema_path = tmp_path / "gantry-schema.json"
    schema_path.write_text(json.dumps(GANTRY_SCHEMA), encoding="utf-8")
    return Workspace(
        tmp_path=tmp_path,
        gantry_bin=gantry_bin,
        schema_path=schema_path,
        log_path=tmp_path / "factlog.jsonl",
    )


def run_target(config_path: Path, stdin_text: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        [sys.executable, "-m", "target_gantry", "--config", str(config_path)],
        input=stdin_text,
        capture_output=True,
        text=True,
        check=False,
        timeout=60,
    )
