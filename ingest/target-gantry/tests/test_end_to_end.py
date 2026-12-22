"""End-to-end through a real bin/mcp: canned Singer messages on the target's
stdin, facts verified back over the same wire. No mocks on the gantry side."""

import json

from conftest import CALLER_IDENTITY, Workspace, run_target

from target_gantry.client import GantryClient

STREAMS = {
    "job": {
        "entity_key": "TRACKOR_KEY",
        "asof_property": "MODIFIED",
        "properties": ["F_NOTE", "CLEARANCE_FT", "F_FLAG"],
    }
}

# Shapes confirmed against tap-onevizion's emitted messages: SCHEMA carries
# stream/schema/key_properties (+ bookmark_properties when incremental),
# full-table RECORDs carry a version, STATE carries value.bookmarks, and
# ACTIVATE_VERSION closes a full-table sweep.
SCHEMA_MSG = {
    "type": "SCHEMA",
    "stream": "job",
    "schema": {
        "type": "object",
        "properties": {
            "TRACKOR_ID": {"type": "integer"},
            "TRACKOR_KEY": {"type": ["string", "null"]},
            "F_NOTE": {"type": ["string", "null"]},
            "CLEARANCE_FT": {"type": ["number", "null"]},
            "F_FLAG": {"type": ["boolean", "null"]},
            "MODIFIED": {"type": ["string", "null"], "format": "date-time"},
        },
    },
    "key_properties": ["TRACKOR_ID"],
    "bookmark_properties": ["MODIFIED"],
}

# 2026-01-02T00:00:00Z
MODIFIED_EPOCH = 1767312000.0


def record_msg(key: str, **fields) -> dict:
    record = {
        "TRACKOR_ID": int(key.split("-")[1]),
        "TRACKOR_KEY": key,
        "MODIFIED": "2026-01-02T00:00:00.000000Z",
        **fields,
    }
    return {"type": "RECORD", "stream": "job", "record": record, "version": 1766400000000}


STATE_MSG = {
    "type": "STATE",
    "value": {"bookmarks": {"JOB": {"MODIFIED": "2026-01-02T00:00:00Z"}}, "currently_syncing": None},
}


def lines(*messages: dict) -> str:
    return "".join(json.dumps(m) + "\n" for m in messages)


def read_back(workspace: Workspace, entity: str) -> dict:
    client = GantryClient(str(workspace.gantry_bin), str(workspace.log_path), str(workspace.schema_path))
    try:
        return client.call("get_current", {"entity": entity})
    finally:
        client.close()


def test_happy_path_facts_land_with_identity_class_and_asof(workspace: Workspace):
    config = workspace.make_config(STREAMS)
    stdin = lines(
        SCHEMA_MSG,
        record_msg("J-1", F_NOTE="hvac pad poured", CLEARANCE_FT=3.5, F_FLAG=True),
        record_msg("J-2", F_NOTE="awaiting inspection"),
        {"type": "ACTIVATE_VERSION", "stream": "job", "version": 1766400000000},
        STATE_MSG,
    )
    result = run_target(config, stdin)

    assert result.returncode == 0, result.stderr
    attributes = read_back(workspace, "job:J-1")["attributes"]
    assert attributes["F_NOTE"]["value"] == "hvac pad poured"
    assert attributes["CLEARANCE_FT"]["value"] == "3.5"
    assert attributes["F_FLAG"]["value"] is True
    for attr in attributes.values():
        assert attr["provenance_class"] == "attested"
        assert float(attr["asof"]) == MODIFIED_EPOCH
    second = read_back(workspace, "job:J-2")["attributes"]
    assert second["F_NOTE"]["value"] == "awaiting inspection"
    # one record = one transaction
    assert len(workspace.log_lines()) == 2
    assert result.stdout == json.dumps(STATE_MSG) + "\n"
    # ACTIVATE_VERSION is noted, not fatal; entity_key is not a key property, so warned
    assert "ACTIVATE_VERSION" in result.stderr
    assert "entity_key" in result.stderr


def test_state_echoed_only_after_every_record_is_acked(workspace: Workspace):
    config = workspace.make_config(STREAMS)
    bad_flag = record_msg("J-2", F_FLAG="yes")  # string against a boolean attribute: gantry rejects at flush
    state_2 = {"type": "STATE", "value": {"bookmarks": {"JOB": {"MODIFIED": "2026-01-03T00:00:00Z"}}}}
    stdin = lines(
        SCHEMA_MSG,
        record_msg("J-1", F_NOTE="ok"),
        STATE_MSG,
        bad_flag,
        state_2,
    )
    result = run_target(config, stdin)

    assert result.returncode != 0
    # STATE_MSG was flushed and echoed; state_2's flush failed, so it must not be
    assert result.stdout == json.dumps(STATE_MSG) + "\n"
    assert "job:J-2" in result.stderr
    assert "value_kind_mismatch" in result.stderr
    # the failing record committed nothing: only J-1's transaction is in the log
    assert len(workspace.log_lines()) == 1


def test_rerun_is_idempotent_replay_with_zero_new_transactions(workspace: Workspace):
    config = workspace.make_config(STREAMS)
    stdin = lines(
        SCHEMA_MSG,
        record_msg("J-1", F_NOTE="hvac pad poured", CLEARANCE_FT=3.5, F_FLAG=True),
        record_msg("J-2", F_NOTE="awaiting inspection"),
        STATE_MSG,
    )
    first = run_target(config, stdin)
    assert first.returncode == 0, first.stderr
    transactions_after_first = len(workspace.log_lines())
    assert transactions_after_first == 2

    second = run_target(config, stdin)
    assert second.returncode == 0, second.stderr
    assert len(workspace.log_lines()) == transactions_after_first
    assert second.stdout == json.dumps(STATE_MSG) + "\n"


def test_rerun_with_reordered_schema_properties_is_still_an_idempotent_replay(workspace: Workspace):
    # No properties allowlist: the mapping derives property order from the
    # SCHEMA message. gantry's payload_digest hashes the facts array in wire
    # order, so a tap catalog that reorders properties between runs must not
    # turn a replay into idempotency_key_reuse.
    config = workspace.make_config({"job": {"entity_key": "TRACKOR_KEY", "asof_property": "MODIFIED"}})

    def schema_with_order(*prop_names: str) -> dict:
        reordered = dict(SCHEMA_MSG)
        base = SCHEMA_MSG["schema"]["properties"]
        keyed = {"TRACKOR_ID": base["TRACKOR_ID"], "TRACKOR_KEY": base["TRACKOR_KEY"], "MODIFIED": base["MODIFIED"]}
        reordered["schema"] = {"type": "object", "properties": {**keyed, **{p: base[p] for p in prop_names}}}
        return reordered

    record = record_msg("J-1", F_NOTE="hvac pad poured", CLEARANCE_FT=3.5, F_FLAG=True)
    first = run_target(config, lines(schema_with_order("F_NOTE", "CLEARANCE_FT", "F_FLAG"), record, STATE_MSG))
    assert first.returncode == 0, first.stderr
    assert len(workspace.log_lines()) == 1

    second = run_target(config, lines(schema_with_order("F_FLAG", "CLEARANCE_FT", "F_NOTE"), record, STATE_MSG))
    assert second.returncode == 0, second.stderr
    assert len(workspace.log_lines()) == 1
    assert second.stdout == json.dumps(STATE_MSG) + "\n"


def test_unmapped_attribute_is_a_startup_failure_naming_it(workspace: Workspace):
    config = workspace.make_config({"job": {"entity_key": "TRACKOR_KEY", "properties": ["F_NOTE", "NOT_IN_GANTRY"]}})
    result = run_target(config, lines(SCHEMA_MSG, record_msg("J-1", F_NOTE="x"), STATE_MSG))

    assert result.returncode != 0
    assert "NOT_IN_GANTRY" in result.stderr
    assert result.stdout == ""
    assert workspace.log_lines() == []


def test_unregistered_caller_identity_is_a_startup_failure(workspace: Workspace):
    config = workspace.make_config(STREAMS, caller_identity="nobody-registered")
    result = run_target(config, lines(SCHEMA_MSG, STATE_MSG))

    assert result.returncode != 0
    assert "llm_extracted" in result.stderr
    assert result.stdout == ""


def test_number_stays_wire_exact_decimal_string(workspace: Workspace):
    # No properties allowlist: the mapping derives all non-key scalars from
    # the SCHEMA message (F_NOTE, CLEARANCE_FT, F_FLAG; TRACKOR_ID is a key
    # property, TRACKOR_KEY is the entity_key, MODIFIED is the asof_property).
    config = workspace.make_config({"job": {"entity_key": "TRACKOR_KEY", "asof_property": "MODIFIED"}})
    # Hand-built line: json.dumps would render 1.10 as 1.1, destroying the
    # exact wire form this test exists to protect.
    record_line = (
        '{"type": "RECORD", "stream": "job", "record": {"TRACKOR_ID": 1, "TRACKOR_KEY": "J-1",'
        ' "CLEARANCE_FT": 1.10, "MODIFIED": "2026-01-02T00:00:00Z"}}\n'
    )
    stdin = json.dumps(SCHEMA_MSG) + "\n" + record_line + json.dumps(STATE_MSG) + "\n"
    result = run_target(config, stdin)

    assert result.returncode == 0, result.stderr
    attributes = read_back(workspace, "job:J-1")["attributes"]
    assert attributes["CLEARANCE_FT"]["value"] == "1.10"


def test_tap_iso_datetime_lands_as_epoch_asof(workspace: Workspace):
    config = workspace.make_config(STREAMS)
    msg = record_msg("J-1", F_NOTE="zoned")
    msg["record"]["MODIFIED"] = "2026-01-02T05:00:00+05:00"  # same instant as MODIFIED_EPOCH
    result = run_target(config, lines(SCHEMA_MSG, msg, STATE_MSG))

    assert result.returncode == 0, result.stderr
    attributes = read_back(workspace, "job:J-1")["attributes"]
    assert float(attributes["F_NOTE"]["asof"]) == MODIFIED_EPOCH


def test_caller_identity_is_recorded_on_the_fact(workspace: Workspace):
    config = workspace.make_config(STREAMS)
    result = run_target(config, lines(SCHEMA_MSG, record_msg("J-1", F_NOTE="who"), STATE_MSG))
    assert result.returncode == 0, result.stderr

    client = GantryClient(str(workspace.gantry_bin), str(workspace.log_path), str(workspace.schema_path))
    try:
        provenance = client.call("get_provenance", {"entity": "job:J-1", "attribute": "F_NOTE"})
    finally:
        client.close()
    assert provenance["caller_identity"] == CALLER_IDENTITY
