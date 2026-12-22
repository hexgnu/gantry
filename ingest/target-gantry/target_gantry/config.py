"""Operator config (config.json): validated fail-closed at load time.

A typo'd key or a malformed value must stop the run before any record is
read: a silently-defaulted config field is how records get asserted with
the wrong identity or against the wrong log.
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path

PROVENANCE_CLASSES = ("measured", "attested", "derived", "llm_extracted")


class ConfigError(Exception):
    """The config file violates its documented shape."""


@dataclass(frozen=True)
class StreamConfig:
    # The record property whose value becomes the entity id,
    # as "<stream lowercased>:<value>".
    entity_key: str
    # Record property carrying the fact's asof as an ISO-8601 datetime
    # (the tap's DATE_TIME wire form); None means gantry defaults asof
    # to assertion time.
    asof_property: str | None
    # Allowlist of record properties to assert. None means every scalar
    # property in the stream's SCHEMA message except key properties, the
    # entity_key, and the asof_property.
    properties: tuple[str, ...] | None


@dataclass(frozen=True)
class Config:
    gantry_bin: str
    gantry_log: str
    gantry_schema: str
    caller_identity: str
    provenance_class: str
    streams: dict[str, StreamConfig]


class _JsonObjectPairs(list):
    """Marker for object_pairs_hook output, so an object's key/value pairs are
    distinguishable from a decoded JSON array while duplicates are checked."""


def _reject_duplicate_keys(node: object, where: str) -> object:
    if isinstance(node, _JsonObjectPairs):
        obj: dict = {}
        for key, value in node:
            if key in obj:
                raise ConfigError(
                    f"{where}: duplicate key {key!r}; JSON parsing would silently keep only the last value"
                )
            obj[key] = _reject_duplicate_keys(value, f"{where}.{key}")
        return obj
    if isinstance(node, list):
        return [_reject_duplicate_keys(item, f"{where}[{i}]") for i, item in enumerate(node)]
    return node


def _parse_config_json(text: str) -> object:
    # json.loads keeps the last of two identical keys silently; a duplicated
    # stream block dropping the first mapping is exactly the kind of quiet
    # config mistake this loader exists to stop.
    return _reject_duplicate_keys(json.loads(text, object_pairs_hook=_JsonObjectPairs), "config")


def _require_str(obj: dict, key: str, where: str) -> str:
    value = obj.get(key)
    if not isinstance(value, str) or not value:
        raise ConfigError(f"{where}: {key} must be a non-empty string")
    return value


def _reject_unknown_keys(obj: dict, known: frozenset[str], where: str) -> None:
    unknown = sorted(set(obj) - known)
    if unknown:
        raise ConfigError(f"{where}: unknown keys {unknown} (typo? known keys: {sorted(known)})")


# batch_size was removed deliberately: buffering records in the target only
# widened the crash blast-radius (unflushed records lost on a crash) while
# delivering zero throughput, since the wire is one assert_facts call per
# record either way. Old configs carrying it fail here with the key named.
_TOP_KEYS = frozenset({"gantry_bin", "gantry_log", "gantry_schema", "caller_identity", "provenance_class", "streams"})
_STREAM_KEYS = frozenset({"entity_key", "asof_property", "properties"})


def _stream_config(name: str, raw: object) -> StreamConfig:
    where = f"streams.{name}"
    if not isinstance(raw, dict):
        raise ConfigError(f"{where}: must be a JSON object")
    _reject_unknown_keys(raw, _STREAM_KEYS, where)
    entity_key = _require_str(raw, "entity_key", where)
    asof_property = None
    if "asof_property" in raw:
        asof_property = _require_str(raw, "asof_property", where)
    properties = None
    if "properties" in raw:
        listed = raw["properties"]
        if not isinstance(listed, list) or not listed or not all(isinstance(p, str) and p for p in listed):
            raise ConfigError(f"{where}: properties must be a non-empty list of property names")
        properties = tuple(listed)
    return StreamConfig(entity_key=entity_key, asof_property=asof_property, properties=properties)


def load_config(path: str) -> Config:
    try:
        raw = _parse_config_json(Path(path).read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise ConfigError(f"cannot read config {path}: {exc}") from exc
    if not isinstance(raw, dict):
        raise ConfigError("config must be a JSON object")
    _reject_unknown_keys(raw, _TOP_KEYS, "config")

    provenance_class = raw.get("provenance_class", "attested")
    if provenance_class not in PROVENANCE_CLASSES:
        raise ConfigError(f"provenance_class must be one of {PROVENANCE_CLASSES}, got {provenance_class!r}")
    streams_raw = raw.get("streams")
    if not isinstance(streams_raw, dict) or not streams_raw:
        raise ConfigError("streams must be a non-empty object mapping stream name to its mapping")

    return Config(
        # gantry_log and gantry_schema are required, not defaulted: bin/mcp's
        # own fallbacks (./factlog.jsonl, built-in demo schema) are debugging
        # conveniences, and an ingest pipeline landing in either silently is
        # an operator mistake this config exists to prevent.
        gantry_bin=_require_str(raw, "gantry_bin", "config"),
        gantry_log=_require_str(raw, "gantry_log", "config"),
        gantry_schema=_require_str(raw, "gantry_schema", "config"),
        caller_identity=_require_str(raw, "caller_identity", "config"),
        provenance_class=provenance_class,
        streams={name: _stream_config(name, s) for name, s in streams_raw.items()},
    )
