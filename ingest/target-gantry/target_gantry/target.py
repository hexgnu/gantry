"""The Singer message loop: SCHEMA registers a stream mapping, RECORD joins
the current batch (records_per_transaction of them share one assert_facts
transaction; the default of 1 is today's one-record-one-transaction wire,
byte for byte), STATE is echoed to stdout only after every record before it
has been acked.

Singer's contract is that an emitted STATE means everything before it is
durable; gantry fsyncs the transaction log before acking, so the echo here
makes that guarantee literal, not aspirational.

Numbers: stdin is parsed with parse_float=str, so a numeric tap value stays
a wire-exact decimal string ("1.10" stays "1.10"); gantry rejects JSON
floats and coerces decimal strings against number-kinded attributes, while
JSON integers pass through as integers.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
from dataclasses import dataclass
from datetime import UTC, datetime

from target_gantry.client import GantryClient, GantryToolError, GantryWireError
from target_gantry.config import Config, ConfigError, StreamConfig, load_config

# Mirrors lib/factlog's pc_rank: the effective class gantry records is
# min(declared, channel ceiling) under this order.
PC_RANK = {"llm_extracted": 0, "derived": 1, "attested": 2, "measured": 3}

# JSON Schema types a fact value can carry. "number" appears here for
# schema-shape detection only: by the time a value reaches us it is a str
# (parse_float=str) or an int, never a float.
_SCALAR_JSON_TYPES = frozenset({"string", "number", "integer", "boolean"})


class TargetError(Exception):
    """Fail-closed: anything that would otherwise drop or corrupt a record."""


def iso_to_epoch(value: str) -> float:
    """Tap DATE_TIME values are ISO-8601 strings; gantry's asof is epoch seconds."""
    try:
        parsed = datetime.fromisoformat(value)
    except ValueError as exc:
        raise TargetError(f"cannot parse ISO-8601 datetime {value!r} for asof") from exc
    if parsed.tzinfo is None:
        # A naive datetime read as local time would make asof (and with it the
        # idempotency key) machine-dependent, breaking replay. The reference
        # tap always emits zoned values; UTC is the one deterministic reading
        # for anything else.
        parsed = parsed.replace(tzinfo=UTC)
    return parsed.timestamp()


def idempotency_key(
    stream: str, entity: str, fact_items: list[tuple[str, str | int | bool]], asof: float | None
) -> str:
    """Deterministic per (stream, entity, field values, asof), so re-running the
    same tap output replays gantry's original acks instead of minting new
    transactions. fact_items must be the same attribute-sorted sequence the
    wire facts array is built from: gantry's payload_digest hashes the facts
    array in wire order, so key and payload must derive from one ordering or
    a reordered tap catalog turns a replay into idempotency_key_reuse.
    32 hex chars stays far under gantry's 256-byte key cap."""
    payload = json.dumps(
        {"stream": stream, "entity": entity, "facts": fact_items, "asof": asof},
        separators=(",", ":"),
    )
    return hashlib.sha256(payload.encode()).hexdigest()[:32]


@dataclass(frozen=True)
class BufferedRecord:
    """One mapped RECORD waiting in the current batch. wire_facts is the
    attribute-sorted sequence both the wire facts array and the idempotency
    key are built from; keeping them one value is what makes a replayed batch
    byte-identical."""

    stream: str
    entity: str
    wire_facts: tuple[tuple[str, str | int | bool], ...]
    asof: float | None


def batch_idempotency_key(records: list[BufferedRecord]) -> str:
    """Deterministic over the whole batch's canonical content, so a rerun of
    the same tap output replays every batch. A single-record batch keeps the
    exact per-record key: logs written before batching landed (and any run at
    records_per_transaction 1) replay instead of re-minting transactions."""
    if len(records) == 1:
        record = records[0]
        return idempotency_key(record.stream, record.entity, list(record.wire_facts), record.asof)
    payload = json.dumps(
        [[r.stream, r.entity, r.wire_facts, r.asof] for r in records],
        separators=(",", ":"),
    )
    return hashlib.sha256(payload.encode()).hexdigest()[:32]


def tombstone_idempotency_key(stream: str, entity: str, attribute: str, *, value: bool, version: object) -> str:
    """Deterministic per (stream, entity, tombstone flip, sweep version): a
    re-run of the same sweep plus its ACTIVATE_VERSION replays the original
    tombstone transactions, while the next sweep's version mints fresh keys."""
    payload = json.dumps(
        {"stream": stream, "entity": entity, "tombstone": [attribute, value], "version": version},
        separators=(",", ":"),
    )
    return hashlib.sha256(payload.encode()).hexdigest()[:32]


def _schema_property_is_scalar(spec: dict) -> bool:
    # A tap property type may be a bare string or a list with "null". Only
    # scalar-typed properties can become facts; object/array-typed ones
    # (e.g. OneVizion EFile payloads) are excluded from default mapping.
    # A {"type": "string", "format": "singer.decimal"} property (the exact-
    # decimal Singer spelling for numbers) is string-typed and so already
    # counts as scalar; no special case needed.
    declared = spec.get("type")
    types = {declared} if isinstance(declared, str) else set(declared or [])
    types.discard("null")
    return bool(types) and types <= _SCALAR_JSON_TYPES


@dataclass(frozen=True)
class StreamState:
    config: StreamConfig
    properties: tuple[str, ...]


def _require(msg: dict, key: str, msg_type: str) -> object:
    value = msg.get(key)
    if value is None:
        raise TargetError(f"{msg_type} message is missing {key!r}: {json.dumps(msg)[:200]}")
    return value


def _note(text: str) -> None:
    sys.stderr.write(f"target-gantry: {text}\n")


class Target:
    def __init__(self, config: Config, client: GantryClient, out=sys.stdout) -> None:
        self.config = config
        self.client = client
        self.out = out
        self.streams: dict[str, StreamState] = {}
        self.records_durable = 0
        self.gantry_attributes: frozenset[str] = frozenset()
        self.gantry_value_kinds: dict[str, str] = {}
        self.buffer: list[BufferedRecord] = []
        # (entity, attribute) pairs already in the buffer: gantry rejects a
        # batch naming one pair twice (duplicate_in_batch), so a record whose
        # pairs intersect forces a flush first.
        self.buffered_pairs: set[tuple[str, str]] = set()
        # Entity ids seen this sweep, per tombstoning stream: one string per
        # record, fine at the 100k records the idempotency table caps a log
        # at anyway. Non-tombstoning streams are never tracked.
        self.swept: dict[str, set[str]] = {}

    def validate_startup(self) -> None:
        """The catalog-vs-schema handshake: every attribute this run could
        assert must exist in gantry's schema, and the configured channel must
        be able to carry the configured provenance class, before any record
        is read. Mismatches are listed all at once, not one per crash."""
        result = self.client.call("describe_schema", {"caller_identity": self.config.caller_identity})
        self.gantry_value_kinds = {a["attribute"]: a["value_kind"] for a in result["attributes"]}
        self.gantry_attributes = frozenset(self.gantry_value_kinds)
        gaps = []
        ceiling = result["caller_channel_max_provenance_class"]
        effective = min(self.config.provenance_class, ceiling, key=PC_RANK.__getitem__)
        if effective == "llm_extracted":
            # This target never supplies source spans, so every llm_extracted
            # fact would be rejected with missing_source_span. An UNREGISTERED
            # identity also reports the llm_extracted floor, so this one check
            # catches both a typo'd caller_identity and a real low-trust channel.
            gaps.append(
                f"caller_identity {self.config.caller_identity!r} resolves to effective provenance class "
                f"llm_extracted (channel ceiling: {ceiling}); register the channel with a higher "
                f"max_provenance_class or lower provenance_class in config"
            )
        gaps.extend(
            f"stream {name}: property {prop!r} is not in gantry's attribute schema"
            for name, stream_config in self.config.streams.items()
            for prop in stream_config.properties or ()
            if prop not in self.gantry_attributes
        )
        for name, stream_config in self.config.streams.items():
            tombstone = stream_config.tombstone_attribute
            if tombstone is None:
                continue
            kind = self.gantry_value_kinds.get(tombstone)
            if kind is None:
                gaps.append(f"stream {name}: tombstone_attribute {tombstone!r} is not in gantry's attribute schema")
            elif kind != "boolean":
                gaps.append(
                    f"stream {name}: tombstone_attribute {tombstone!r} has value_kind {kind!r}; "
                    f"a tombstone must be a boolean attribute"
                )
        if gaps:
            raise TargetError("startup validation failed:\n  " + "\n  ".join(gaps))

    def run(self, lines) -> None:
        for raw in lines:
            if not raw.strip():
                continue
            try:
                msg = json.loads(raw, parse_float=str)
            except json.JSONDecodeError as exc:
                raise TargetError(f"undecodable input line: {raw[:200]!r}") from exc
            msg_type = msg.get("type")
            if msg_type == "SCHEMA":
                self._handle_schema(msg)
            elif msg_type == "RECORD":
                self._handle_record(msg)
            elif msg_type == "STATE":
                # The covering batch is flushed first, so every record before
                # this line is asserted and acked (acked means fsynced) and
                # the echo's durability promise holds.
                self._flush()
                try:
                    self.out.write(raw if raw.endswith("\n") else raw + "\n")
                    self.out.flush()
                except OSError as exc:
                    raise TargetError(
                        f"stdout closed by consumer; {self.records_durable} records already durable"
                    ) from exc
            elif msg_type == "ACTIVATE_VERSION":
                self._handle_activate_version(msg)
            else:
                # Singer taps may emit types a target doesn't handle.
                _note(f"ignoring unhandled message type {msg_type!r}")
        # EOF: a tap whose output ends mid-batch (no trailing STATE) still
        # gets every record durable or the run fails naming the batch.
        self._flush()

    def _handle_schema(self, msg: dict) -> None:
        stream = str(_require(msg, "stream", "SCHEMA"))
        if ":" in stream:
            # ':' is the entity-id delimiter (entity = stream.lower() + ':' +
            # key value); a stream named around it could collide with another
            # stream's entities, so it is rejected, never escaped.
            raise TargetError(
                f"stream name {stream!r} contains ':', the entity-id delimiter "
                f"(entity ids are '<stream lowercased>:<key value>'); rename the stream"
            )
        stream_config = self.config.streams.get(stream)
        if stream_config is None:
            # Fail-closed: an unmapped stream's records would be dropped
            # silently, which a target must never do.
            raise TargetError(
                f"stream {stream!r} has no mapping in config streams; add one or deselect it in the tap catalog"
            )
        key_properties = msg.get("key_properties") or []
        if stream_config.entity_key not in key_properties:
            _note(
                f"warning: stream {stream}: entity_key {stream_config.entity_key!r} is not in "
                f"key_properties {key_properties}; entity ids may not be stable"
            )
        properties = stream_config.properties
        if properties is None:
            schema = _require(msg, "schema", "SCHEMA")
            excluded = {stream_config.entity_key, stream_config.asof_property, *key_properties}
            properties = tuple(
                name
                for name, spec in schema.get("properties", {}).items()
                if name not in excluded and isinstance(spec, dict) and _schema_property_is_scalar(spec)
            )
            missing = [p for p in properties if p not in self.gantry_attributes]
            if missing:
                raise TargetError(
                    f"stream {stream}: derived properties {missing} are not in gantry's attribute schema; "
                    f"add them to the schema or set an explicit properties allowlist"
                )
        self.streams[stream] = StreamState(config=stream_config, properties=properties)

    def _handle_record(self, msg: dict) -> None:
        stream = str(_require(msg, "stream", "RECORD"))
        state = self.streams.get(stream)
        if state is None:
            raise TargetError(f"RECORD for stream {stream!r} arrived before its SCHEMA")
        record = _require(msg, "record", "RECORD")
        key_value = record.get(state.config.entity_key)
        if key_value is None or key_value == "":
            raise TargetError(
                f"stream {stream}: record has no {state.config.entity_key!r} value, cannot form an "
                f"entity id: {json.dumps(record)[:500]}"
            )
        # str() is the one stringification: int 7 and string "7" are the same
        # entity, but an upstream type flip to "07" is a different one. Keeping
        # the key's string form stable is an upstream-contract expectation
        # (README, entity-id scheme).
        key_text = str(key_value)
        if ":" in key_text:
            raise TargetError(
                f"stream {stream}: {state.config.entity_key!r} value {key_text!r} contains ':', "
                f"the entity-id delimiter (entity ids are '<stream lowercased>:<key value>'); "
                f"such keys are rejected, never escaped"
            )
        entity = f"{stream.lower()}:{key_text}"
        if state.config.tombstone_attribute is not None:
            # Sighted, not asserted: an all-null record still proves the
            # entity exists upstream, so it must not be tombstoned.
            self.swept.setdefault(stream, set()).add(entity)
        asof = self._record_asof(state, record, stream, entity)
        facts = self._record_facts(state, record, stream, entity)
        if not facts:
            _note(f"stream {stream} entity {entity}: every mapped property is null/empty, nothing to assert")
            return

        # One attribute-sorted sequence drives both the wire facts array and
        # the idempotency key, so a SCHEMA that lists the same properties in
        # a different order still replays byte-identically.
        wire_facts = tuple(sorted(facts.items()))
        pairs = {(entity, attribute) for attribute, _ in wire_facts}
        if pairs & self.buffered_pairs:
            # gantry rejects a batch naming one (entity, attribute) twice
            # (duplicate_in_batch), so an upstream re-emit of an entity inside
            # the batching window becomes two transactions, flushed in input
            # order: supersession per (entity, attribute) is unaffected.
            self._flush()
        self.buffer.append(BufferedRecord(stream=stream, entity=entity, wire_facts=wire_facts, asof=asof))
        self.buffered_pairs |= pairs
        if len(self.buffer) >= self.config.records_per_transaction:
            self._flush()

    def _flush(self) -> None:
        """Commit the buffered batch as ONE assert_facts transaction: one
        entity snapshot per record, all of them superseding atomically (a
        time-travel read never sees half a batch) under one fsync. The ack
        means fsynced. An idempotent replay (same key, byte-identical
        payload) answers ok with the original transaction, indistinguishable
        from success, exactly what a re-run of the same tap output should be.
        Any ok:false is fatal and rejects the whole batch: a target must not
        drop records silently."""
        if not self.buffer:
            return
        fact_entries = []
        for buffered in self.buffer:
            for attribute, value in buffered.wire_facts:
                entry: dict[str, object] = {
                    "entity": buffered.entity,
                    "attribute": attribute,
                    "value": value,
                    "provenance_class": self.config.provenance_class,
                }
                if buffered.asof is not None:
                    entry["asof"] = buffered.asof
                fact_entries.append(entry)
        params = {
            "caller_identity": self.config.caller_identity,
            "idempotency_key": batch_idempotency_key(self.buffer),
            "facts": fact_entries,
        }
        try:
            self.client.call("assert_facts", params)
        except GantryToolError as exc:
            if len(self.buffer) == 1:
                raise TargetError(f"record for entity {self.buffer[0].entity} rejected: {exc}") from exc
            entities = ", ".join(dict.fromkeys(b.entity for b in self.buffer))
            raise TargetError(
                f"batch of {len(self.buffer)} records rejected whole (entities {entities}): {exc}"
            ) from exc
        self.records_durable += len(self.buffer)
        self.buffer.clear()
        self.buffered_pairs.clear()

    def _handle_activate_version(self, msg: dict) -> None:
        stream = str(_require(msg, "stream", "ACTIVATE_VERSION"))
        # Flush first: the diff below must run against a fully committed
        # sweep, and a batch that gantry would reject must fail the run
        # before any tombstone is written.
        self._flush()
        stream_config = self.config.streams.get(stream)
        if stream_config is None or stream_config.tombstone_attribute is None:
            # Facts are append-only here, so version-based deletion has no
            # meaning to apply: a trackor deleted upstream keeps its last
            # facts current (README, Guarantees and limits).
            _note(f"ACTIVATE_VERSION for stream {stream!r} acknowledged and ignored")
            return
        tombstone = stream_config.tombstone_attribute
        version = _require(msg, "version", "ACTIVATE_VERSION")
        prefix = f"{stream.lower()}:"
        swept = self.swept.get(stream, set())
        existing = self._all_entities(stream, prefix, tombstone_filter=None)
        tombstoned = self._all_entities(stream, prefix, tombstone_filter=tombstone)
        # Already-tombstoned entities stay vanished silently: re-asserting
        # true every sweep would mint a transaction per sweep for no change.
        vanished = sorted(existing - swept - tombstoned)
        for entity in vanished:
            self._assert_tombstone(stream, entity, tombstone, value=True, version=version)
        cleared = 0
        for entity in sorted(swept & tombstoned):
            # Candidates are rare (only previously-tombstoned entities that
            # reappeared), so one get_current read each is cheap; it confirms
            # the CURRENT value really is true before superseding it, so a
            # re-run of this sweep asserts nothing the second time.
            current = self.client.call("get_current", {"entity": entity, "attributes": [tombstone]})
            view = current["attributes"].get(tombstone)
            if view is not None and view["value"] is True:
                self._assert_tombstone(stream, entity, tombstone, value=False, version=version)
                cleared += 1
        _note(
            f"ACTIVATE_VERSION for stream {stream!r}: {len(vanished)} entities tombstoned, "
            f"{cleared} tombstones cleared ({len(swept)} swept, {len(existing)} known)"
        )
        self.swept[stream] = set()

    def _all_entities(self, stream: str, prefix: str, tombstone_filter: str | None) -> frozenset[str]:
        params: dict[str, object] = {"entity_prefix": prefix}
        if tombstone_filter is not None:
            params["attribute"] = tombstone_filter
            params["attribute_value"] = True
        result = self.client.call("find_entities", params)
        if result["truncated"]:
            # find_entities answers at most 1000 entities (the server cap; a
            # documented limitation of tombstoning). Diffing a partial list
            # would tombstone entities that are merely beyond the cap, so the
            # only safe answer is no answer.
            raise TargetError(
                f"stream {stream}: find_entities for prefix {prefix!r} is truncated at the server's "
                f"1000-entity response cap; a partial diff would tombstone live entities, so no "
                f"tombstones were written (tombstoning is limited to streams under 1000 entities)"
            )
        return frozenset(result["entities"])

    def _assert_tombstone(self, stream: str, entity: str, attribute: str, *, value: bool, version: object) -> None:
        params = {
            "caller_identity": self.config.caller_identity,
            "idempotency_key": tombstone_idempotency_key(stream, entity, attribute, value=value, version=version),
            "facts": [
                {
                    "entity": entity,
                    "attribute": attribute,
                    "value": value,
                    "provenance_class": self.config.provenance_class,
                }
            ],
        }
        try:
            self.client.call("assert_facts", params)
        except GantryToolError as exc:
            raise TargetError(
                f"tombstone {attribute}={str(value).lower()} for entity {entity} rejected: {exc}"
            ) from exc

    @staticmethod
    def _record_asof(state: StreamState, record: dict, stream: str, entity: str) -> float | None:
        if state.config.asof_property is None:
            return None
        raw_asof = record.get(state.config.asof_property)
        if raw_asof is None or raw_asof == "":
            return None
        if not isinstance(raw_asof, str):
            raise TargetError(
                f"stream {stream} entity {entity}: {state.config.asof_property!r} must be an "
                f"ISO-8601 string, got {raw_asof!r}"
            )
        return iso_to_epoch(raw_asof)

    @staticmethod
    def _record_facts(state: StreamState, record: dict, stream: str, entity: str) -> dict[str, str | int | bool]:
        # Duplicate (entity, attribute) within one transaction cannot happen:
        # facts is keyed by property name, and json.loads already collapses a
        # duplicated JSON key to its last value.
        facts: dict[str, str | int | bool] = {}
        for prop in state.properties:
            value = record.get(prop)
            if value is None or value == "":
                # gantry rejects empty strings outright (never a valid fact
                # value); an empty cell is an absent value, same as null.
                continue
            if not isinstance(value, (str, int, bool)):
                raise TargetError(
                    f"stream {stream} entity {entity}: property {prop!r} is not a scalar "
                    f"({type(value).__name__}); map only scalar properties"
                )
            facts[prop] = value
        return facts


def main() -> None:
    parser = argparse.ArgumentParser(
        prog="target-gantry",
        description="Singer target that loads tap output into gantry's fact log.",
    )
    parser.add_argument("--config", required=True, help="path to config.json (see config.sample.json)")
    args = parser.parse_args()
    client = None
    try:
        config = load_config(args.config)
        client = GantryClient(config.gantry_bin, config.gantry_log, config.gantry_schema)
        target = Target(config, client)
        target.validate_startup()
        target.run(sys.stdin)
    except (ConfigError, TargetError, GantryWireError, GantryToolError) as exc:
        # When stdout's consumer died, the interpreter's exit-time flush of
        # sys.stdout would raise again and print an "Exception ignored"
        # traceback after our one-line error; pointing the fd at /dev/null
        # keeps that line the whole story.
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
        sys.exit(f"target-gantry: {exc}")
    finally:
        if client is not None:
            client.close()
