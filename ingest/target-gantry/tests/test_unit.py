"""Unit tests for the two pure functions whose determinism the pipeline
leans on: idempotency_key (replay identity) and iso_to_epoch (asof)."""

import pytest

from target_gantry.target import TargetError, idempotency_key, iso_to_epoch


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
