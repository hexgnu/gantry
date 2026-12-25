"""The real Case's chain is real, not two independent runs reported
together (quickstart.md Scenario B, spec.md User Story 1
acceptance scenario 2): the Plan-stage outcome's input (settled_by's
left-hand {entity, attribute} keys) must equal exactly the Decide-stage
requirement ids whose actual verdict is cannot_evaluate."""

from __future__ import annotations

from report import requirement_entity_attribute
from run import run_case_axis


def test_plan_stage_input_is_exactly_decides_cannot_evaluate_set():
    case_report = run_case_axis()

    decide_outcomes = [o for o in case_report.stage_outcomes if o.stage == "decide"]
    plan_outcomes = [o for o in case_report.stage_outcomes if o.stage == "plan"]
    assert len(plan_outcomes) == 1, "exactly one Plan-stage StageOutcome per Case run"
    plan_outcome = plan_outcomes[0]

    from cases.hvac_cits_115 import CASE

    requirements_by_id = {f"{r['clause']}::{r['entity']}": r for r in CASE["requirements"]}
    open_outcomes = [o for o in decide_outcomes if o.actual is not None and o.actual["verdict"] == "cannot_evaluate"]
    expected_open_keys = {
        requirement_entity_attribute(requirements_by_id[o.requirement_id]) for o in open_outcomes if o.requirement_id
    }
    assert expected_open_keys, "the real Case must have at least one open requirement to make this test non-vacuous"

    assert plan_outcome.actual is not None
    settled_input_keys = {(entry[0]["entity"], entry[0]["attribute"]) for entry in plan_outcome.actual["settled_by"]}
    assert settled_input_keys == expected_open_keys
