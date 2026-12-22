"""Config loading is fail-closed: a duplicated JSON key anywhere in the file
must stop the run naming the key, because json.loads would otherwise keep the
last value and silently drop the first mapping."""

import json
from pathlib import Path

import pytest

from target_gantry.config import ConfigError, load_config

VALID_CONFIG = {
    "gantry_bin": "/bin/true",
    "gantry_log": "/var/lib/gantry/factlog.jsonl",
    "gantry_schema": "/etc/gantry/schema.json",
    "caller_identity": "ingest-test",
    "streams": {"job": {"entity_key": "TRACKOR_KEY"}},
}


def write(tmp_path: Path, text: str) -> str:
    config_path = tmp_path / "config.json"
    config_path.write_text(text, encoding="utf-8")
    return str(config_path)


def test_valid_config_loads(tmp_path: Path):
    config = load_config(write(tmp_path, json.dumps(VALID_CONFIG)))
    assert config.caller_identity == "ingest-test"
    assert config.streams["job"].entity_key == "TRACKOR_KEY"


def test_duplicate_stream_block_is_a_startup_failure_naming_the_key(tmp_path: Path):
    text = json.dumps(VALID_CONFIG).replace(
        '"streams": {"job": {"entity_key": "TRACKOR_KEY"}}',
        '"streams": {"job": {"entity_key": "TRACKOR_KEY", "properties": ["F_NOTE"]}, '
        '"job": {"entity_key": "TRACKOR_KEY", "properties": ["CLEARANCE_FT"]}}',
    )
    with pytest.raises(ConfigError, match=r"config\.streams: duplicate key 'job'"):
        load_config(write(tmp_path, text))


def test_duplicate_top_level_key_is_a_startup_failure(tmp_path: Path):
    text = json.dumps(VALID_CONFIG)[:-1] + ', "caller_identity": "someone-else"}'
    with pytest.raises(ConfigError, match=r"config: duplicate key 'caller_identity'"):
        load_config(write(tmp_path, text))


def test_removed_batch_size_key_fails_loudly_naming_it(tmp_path: Path):
    # batch_size was removed (buffering widened the crash blast-radius for
    # zero throughput); an old config carrying it must fail naming the key,
    # not silently ignore it. records_per_transaction is its honest successor.
    with pytest.raises(ConfigError, match=r"unknown keys \['batch_size'\]"):
        load_config(write(tmp_path, json.dumps({**VALID_CONFIG, "batch_size": 100})))


def test_records_per_transaction_defaults_to_one_and_loads_when_valid(tmp_path: Path):
    assert load_config(write(tmp_path, json.dumps(VALID_CONFIG))).records_per_transaction == 1
    loaded = load_config(write(tmp_path, json.dumps({**VALID_CONFIG, "records_per_transaction": 100})))
    assert loaded.records_per_transaction == 100


@pytest.mark.parametrize("bad", [0, -1, "100", 1.5, True])
def test_records_per_transaction_rejects_non_positive_and_non_int(tmp_path: Path, bad):
    with pytest.raises(ConfigError, match="records_per_transaction must be an integer >= 1"):
        load_config(write(tmp_path, json.dumps({**VALID_CONFIG, "records_per_transaction": bad})))


def test_tombstone_attribute_loads_and_rejects_empty(tmp_path: Path):
    streams = {"job": {"entity_key": "TRACKOR_KEY", "tombstone_attribute": "IS_DELETED"}}
    loaded = load_config(write(tmp_path, json.dumps({**VALID_CONFIG, "streams": streams})))
    assert loaded.streams["job"].tombstone_attribute == "IS_DELETED"
    assert load_config(write(tmp_path, json.dumps(VALID_CONFIG))).streams["job"].tombstone_attribute is None

    streams = {"job": {"entity_key": "TRACKOR_KEY", "tombstone_attribute": ""}}
    with pytest.raises(ConfigError, match="tombstone_attribute must be a non-empty string"):
        load_config(write(tmp_path, json.dumps({**VALID_CONFIG, "streams": streams})))
