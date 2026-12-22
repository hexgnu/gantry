"""Tombstoning on ACTIVATE_VERSION, end to end through a real bin/mcp: a
full-table sweep tracks which entities it saw, and the version close diffs
that set against gantry's known entities. Vanished entities get one boolean
tombstone fact on top of their kept facts; reappearing entities get the
tombstone cleared."""

import json

from conftest import Workspace, run_target

from target_gantry.client import GantryClient

TOMBSTONE_STREAMS = {
    "job": {
        "entity_key": "TRACKOR_KEY",
        "properties": ["F_NOTE"],
        "tombstone_attribute": "IS_DELETED",
    }
}

SCHEMA_MSG = {
    "type": "SCHEMA",
    "stream": "job",
    "schema": {
        "type": "object",
        "properties": {
            "TRACKOR_KEY": {"type": ["string", "null"]},
            "F_NOTE": {"type": ["string", "null"]},
        },
    },
    "key_properties": ["TRACKOR_KEY"],
}

STATE_MSG = {"type": "STATE", "value": {"bookmarks": {}}}


def sweep_lines(*keys: str, version: int, note: str = "note") -> str:
    messages = [SCHEMA_MSG]
    messages += [
        {"type": "RECORD", "stream": "job", "record": {"TRACKOR_KEY": k, "F_NOTE": note}, "version": version}
        for k in keys
    ]
    messages.append({"type": "ACTIVATE_VERSION", "stream": "job", "version": version})
    messages.append(STATE_MSG)
    return "".join(json.dumps(m) + "\n" for m in messages)


def gantry_call(workspace: Workspace, tool: str, params: dict) -> dict:
    client = GantryClient(str(workspace.gantry_bin), str(workspace.log_path), str(workspace.schema_path))
    try:
        return client.call(tool, params)
    finally:
        client.close()


def current_attributes(workspace: Workspace, entity: str) -> dict:
    return gantry_call(workspace, "get_current", {"entity": entity})["attributes"]


def test_vanished_entity_gets_tombstone_and_keeps_its_facts(workspace: Workspace):
    config = workspace.make_config(TOMBSTONE_STREAMS)
    first = run_target(config, sweep_lines("J-1", "J-2", version=1))
    assert first.returncode == 0, first.stderr
    # Nothing vanished on the first sweep: no tombstone facts at all.
    assert "IS_DELETED" not in workspace.log_path.read_text(encoding="utf-8")

    second = run_target(config, sweep_lines("J-1", version=2))
    assert second.returncode == 0, second.stderr
    assert "1 entities tombstoned" in second.stderr

    gone = current_attributes(workspace, "job:J-2")
    # The tombstone is an ADDITIONAL current fact a verdict rule can gate on;
    # the entity's real facts stay current underneath it.
    assert gone["IS_DELETED"]["value"] is True
    assert gone["F_NOTE"]["value"] == "note"
    assert "IS_DELETED" not in current_attributes(workspace, "job:J-1")


def test_reappearing_entity_gets_its_tombstone_cleared(workspace: Workspace):
    config = workspace.make_config(TOMBSTONE_STREAMS)
    assert run_target(config, sweep_lines("J-1", "J-2", version=1)).returncode == 0
    assert run_target(config, sweep_lines("J-1", version=2)).returncode == 0
    assert current_attributes(workspace, "job:J-2")["IS_DELETED"]["value"] is True

    third = run_target(config, sweep_lines("J-1", "J-2", version=3, note="back"))
    assert third.returncode == 0, third.stderr
    assert "1 tombstones cleared" in third.stderr
    back = current_attributes(workspace, "job:J-2")
    assert back["IS_DELETED"]["value"] is False
    assert back["F_NOTE"]["value"] == "back"


def test_rerun_of_the_same_sweep_and_version_replays_with_zero_new_transactions(workspace: Workspace):
    config = workspace.make_config(TOMBSTONE_STREAMS)
    assert run_target(config, sweep_lines("J-1", "J-2", version=1)).returncode == 0
    assert run_target(config, sweep_lines("J-1", version=2)).returncode == 0
    transactions = len(workspace.log_lines())

    rerun = run_target(config, sweep_lines("J-1", version=2))
    assert rerun.returncode == 0, rerun.stderr
    assert len(workspace.log_lines()) == transactions
    assert rerun.stdout == json.dumps(STATE_MSG) + "\n"


def test_truncated_find_entities_is_fatal_and_writes_no_tombstones(workspace: Workspace):
    # find_entities answers at most 1000 entities; past that the diff would
    # be partial and tombstone live entities, so the run must die instead.
    client = GantryClient(str(workspace.gantry_bin), str(workspace.log_path), str(workspace.schema_path))
    try:
        client.call(
            "assert_facts",
            {
                "caller_identity": "ingest-test",
                "facts": [
                    {
                        "entity": f"job:S-{i:04d}",
                        "attribute": "F_NOTE",
                        "value": "seeded",
                        "provenance_class": "attested",
                    }
                    for i in range(1001)
                ],
            },
        )
    finally:
        client.close()
    transactions_after_seed = len(workspace.log_lines())

    config = workspace.make_config(TOMBSTONE_STREAMS)
    result = run_target(config, sweep_lines("J-1", version=1))
    assert result.returncode != 0
    assert "1000-entity response cap" in result.stderr
    # The J-1 record itself committed before ACTIVATE_VERSION; the failure
    # must have written no tombstone on top of it.
    assert len(workspace.log_lines()) == transactions_after_seed + 1
    assert "IS_DELETED" not in workspace.log_path.read_text(encoding="utf-8")


def test_without_tombstone_attribute_activate_version_stays_ignored(workspace: Workspace):
    config = workspace.make_config({"job": {"entity_key": "TRACKOR_KEY", "properties": ["F_NOTE"]}})
    assert run_target(config, sweep_lines("J-1", "J-2", version=1)).returncode == 0
    second = run_target(config, sweep_lines("J-1", version=2))
    assert second.returncode == 0, second.stderr
    assert "ACTIVATE_VERSION for stream 'job' acknowledged and ignored" in second.stderr
    assert "IS_DELETED" not in workspace.log_path.read_text(encoding="utf-8")


def test_tombstone_attribute_gaps_are_startup_failures_listed_together(workspace: Workspace):
    config = workspace.make_config(
        {
            "job": {"entity_key": "TRACKOR_KEY", "properties": ["F_NOTE"], "tombstone_attribute": "NOT_IN_GANTRY"},
            "site": {"entity_key": "TRACKOR_KEY", "properties": ["F_NOTE"], "tombstone_attribute": "F_NOTE"},
        }
    )
    result = run_target(config, sweep_lines("J-1", version=1))
    assert result.returncode != 0
    assert "tombstone_attribute 'NOT_IN_GANTRY' is not in gantry's attribute schema" in result.stderr
    assert "tombstone_attribute 'F_NOTE' has value_kind 'string'" in result.stderr
    assert workspace.log_lines() == []
