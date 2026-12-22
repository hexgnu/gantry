"""Unit tests for the pure functions whose determinism the pipeline leans
on: the idempotency keys (replay identity, per record, per batch, and per
tombstone) and iso_to_epoch (asof)."""

import pytest

from target_gantry.target import (
    BufferedRecord,
    TargetError,
    batch_idempotency_key,
    idempotency_key,
    iso_to_epoch,
    tombstone_idempotency_key,
)


def test_idempotency_key_is_deterministic_and_order_insensitive():
    forward = idempotency_key("job", "job:J-1", sorted({"a": "1", "b": True}.items()), 1767312000.0)
    reversed_insertion = idempotency_key("job", "job:J-1", sorted({"b": True, "a": "1"}.items()), 1767312000.0)
    assert forward == reversed_insertion
    assert forward == idempotency_key("job", "job:J-1", sorted({"a": "1", "b": True}.items()), 1767312000.0)
    assert len(forward) == 32
    assert all(c in "0123456789abcdef" for c in forward)


def test_idempotency_key_changes_with_any_input():
    base = idempotency_key("job", "job:J-1", [("a", "1")], 1767312000.0)
    assert idempotency_key("job", "job:J-1", [("a", "2")], 1767312000.0) != base
    assert idempotency_key("job", "job:J-2", [("a", "1")], 1767312000.0) != base
    assert idempotency_key("site", "job:J-1", [("a", "1")], 1767312000.0) != base
    assert idempotency_key("job", "job:J-1", [("a", "1")], None) != base


def buffered(entity: str, facts: tuple, asof: float | None = 1767312000.0) -> BufferedRecord:
    return BufferedRecord(stream="job", entity=entity, wire_facts=facts, asof=asof)


def test_single_record_batch_key_is_byte_identical_to_the_per_record_key():
    # Logs written before batching landed must replay at the default of 1:
    # the key derivation for a one-record batch is the pre-batching one.
    record = buffered("job:J-1", (("a", "1"), ("b", True)))
    assert batch_idempotency_key([record]) == idempotency_key("job", "job:J-1", [("a", "1"), ("b", True)], record.asof)


def test_batch_key_is_deterministic_and_sensitive_to_every_record():
    records = [buffered("job:J-1", (("a", "1"),)), buffered("job:J-2", (("a", "2"),))]
    key = batch_idempotency_key(records)
    assert key == batch_idempotency_key(list(records))
    assert len(key) == 32
    assert batch_idempotency_key(list(reversed(records))) != key
    assert batch_idempotency_key([records[0], buffered("job:J-2", (("a", "3"),))]) != key
    assert batch_idempotency_key(records[:1]) != key


def test_tombstone_key_separates_entity_direction_and_sweep_version():
    base = tombstone_idempotency_key("job", "job:J-1", "IS_DELETED", value=True, version=7)
    assert base == tombstone_idempotency_key("job", "job:J-1", "IS_DELETED", value=True, version=7)
    assert tombstone_idempotency_key("job", "job:J-2", "IS_DELETED", value=True, version=7) != base
    assert tombstone_idempotency_key("job", "job:J-1", "IS_DELETED", value=False, version=7) != base
    assert tombstone_idempotency_key("job", "job:J-1", "IS_DELETED", value=True, version=8) != base


def test_iso_to_epoch_handles_tap_wire_forms():
    assert iso_to_epoch("2026-01-02T00:00:00Z") == 1767312000.0
    # singer's Transformer normalizes datetimes to microsecond precision
    assert iso_to_epoch("2026-01-02T00:00:00.000000Z") == 1767312000.0
    assert iso_to_epoch("2026-01-02T05:00:00+05:00") == 1767312000.0
    # a naive value reads as UTC, never local time (machine-independent replay)
    assert iso_to_epoch("2026-01-02T00:00:00") == 1767312000.0


def test_iso_to_epoch_rejects_garbage():
    with pytest.raises(TargetError, match="ISO-8601"):
        iso_to_epoch("last tuesday")
