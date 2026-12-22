"""records_per_transaction > 1, end to end: a batch is ONE assert_facts
transaction under one idempotency key, so it replays whole, fails whole, and
echoes STATE only after it is acked."""

import json

from conftest import Workspace, run_target
from test_end_to_end import SCHEMA_MSG, STATE_MSG, STREAMS, lines, read_back, record_msg


def test_batch_shares_one_transaction_and_a_rerun_replays_it(workspace: Workspace):
    config = workspace.make_config(STREAMS, records_per_transaction=100)
    stdin = lines(
        SCHEMA_MSG,
        record_msg("J-1", F_NOTE="one"),
        record_msg("J-2", F_NOTE="two"),
        record_msg("J-3", F_NOTE="three"),
        STATE_MSG,
    )
    first = run_target(config, stdin)
    assert first.returncode == 0, first.stderr
    assert len(workspace.log_lines()) == 1
    assert first.stdout == json.dumps(STATE_MSG) + "\n"
    assert read_back(workspace, "job:J-3")["attributes"]["F_NOTE"]["value"] == "three"

    rerun = run_target(config, stdin)
    assert rerun.returncode == 0, rerun.stderr
    assert len(workspace.log_lines()) == 1
    assert rerun.stdout == json.dumps(STATE_MSG) + "\n"


def test_mid_batch_rejection_fails_whole_with_no_state_escape_and_fixed_rerun_commits_once(workspace: Workspace):
    config = workspace.make_config(STREAMS, records_per_transaction=100)
    bad = lines(
        SCHEMA_MSG,
        record_msg("J-1", F_NOTE="fine"),
        record_msg("J-2", F_FLAG="yes"),  # string against a boolean attribute
        STATE_MSG,
    )
    result = run_target(config, bad)
    assert result.returncode != 0
    # The whole batch's transaction was rejected: nothing committed, and the
    # covering STATE must not have escaped to stdout.
    assert result.stdout == ""
    assert workspace.log_lines() == []
    assert "batch of 2 records rejected whole" in result.stderr
    assert "job:J-1" in result.stderr
    assert "job:J-2" in result.stderr
    assert "value_kind_mismatch" in result.stderr

    fixed = lines(
        SCHEMA_MSG,
        record_msg("J-1", F_NOTE="fine"),
        record_msg("J-2", F_FLAG=True),
        STATE_MSG,
    )
    rerun = run_target(config, fixed)
    assert rerun.returncode == 0, rerun.stderr
    assert len(workspace.log_lines()) == 1
    assert rerun.stdout == json.dumps(STATE_MSG) + "\n"


def test_same_entity_twice_in_the_window_force_flushes_preserving_supersession_order(workspace: Workspace):
    config = workspace.make_config(STREAMS, records_per_transaction=100)
    stdin = lines(
        SCHEMA_MSG,
        record_msg("J-1", F_NOTE="first"),
        record_msg("J-1", F_NOTE="second"),
        STATE_MSG,
    )
    result = run_target(config, stdin)
    assert result.returncode == 0, result.stderr
    # gantry rejects duplicate (entity, attribute) within one transaction, so
    # the re-emit split the window into two transactions in input order.
    assert len(workspace.log_lines()) == 2
    assert read_back(workspace, "job:J-1")["attributes"]["F_NOTE"]["value"] == "second"


def test_eof_flushes_a_partial_batch_with_no_trailing_state(workspace: Workspace):
    config = workspace.make_config(STREAMS, records_per_transaction=100)
    result = run_target(config, lines(SCHEMA_MSG, record_msg("J-1", F_NOTE="tail")))
    assert result.returncode == 0, result.stderr
    assert len(workspace.log_lines()) == 1
    assert read_back(workspace, "job:J-1")["attributes"]["F_NOTE"]["value"] == "tail"


def test_reordered_schema_properties_still_replay_a_multi_record_batch(workspace: Workspace):
    # The batch idempotency key hashes each record's facts attribute-sorted;
    # a tap catalog that reorders properties between runs must not turn a
    # replay into a second transaction.
    config = workspace.make_config(
        {"job": {"entity_key": "TRACKOR_KEY", "asof_property": "MODIFIED"}},
        records_per_transaction=100,
    )

    def schema_with_order(*prop_names: str) -> dict:
        base = SCHEMA_MSG["schema"]["properties"]
        keyed = {"TRACKOR_ID": base["TRACKOR_ID"], "TRACKOR_KEY": base["TRACKOR_KEY"], "MODIFIED": base["MODIFIED"]}
        return {
            **SCHEMA_MSG,
            "schema": {"type": "object", "properties": {**keyed, **{p: base[p] for p in prop_names}}},
        }

    records = [
        record_msg("J-1", F_NOTE="hvac pad poured", CLEARANCE_FT=3.5, F_FLAG=True),
        record_msg("J-2", F_NOTE="awaiting inspection", F_FLAG=False),
    ]
    first = run_target(config, lines(schema_with_order("F_NOTE", "CLEARANCE_FT", "F_FLAG"), *records, STATE_MSG))
    assert first.returncode == 0, first.stderr
    assert len(workspace.log_lines()) == 1

    second = run_target(config, lines(schema_with_order("F_FLAG", "CLEARANCE_FT", "F_NOTE"), *records, STATE_MSG))
    assert second.returncode == 0, second.stderr
    assert len(workspace.log_lines()) == 1


def test_activate_version_flushes_the_pending_batch_before_the_tombstone_diff(workspace: Workspace):
    streams = {"job": {"entity_key": "TRACKOR_KEY", "properties": ["F_NOTE"], "tombstone_attribute": "IS_DELETED"}}
    config = workspace.make_config(streams, records_per_transaction=100)

    def sweep(*keys: str, version: int) -> str:
        messages = [SCHEMA_MSG]
        messages += [{"type": "RECORD", "stream": "job", "record": {"TRACKOR_KEY": k, "F_NOTE": "n"}} for k in keys]
        messages.append({"type": "ACTIVATE_VERSION", "stream": "job", "version": version})
        messages.append(STATE_MSG)
        return lines(*messages)

    assert run_target(config, sweep("J-1", "J-2", version=1)).returncode == 0
    second = run_target(config, sweep("J-1", version=2))
    assert second.returncode == 0, second.stderr
    attributes = read_back(workspace, "job:J-2")["attributes"]
    assert attributes["IS_DELETED"]["value"] is True
    assert "IS_DELETED" not in read_back(workspace, "job:J-1")["attributes"]
