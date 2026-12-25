"""quickstart.md Scenario G: zero open requirements (every requirement
already decidable): the Plan-stage StageOutcome must still be present,
showing a real (trivially empty) plan, never omitted."""

from __future__ import annotations

CASE: dict = {
    "case_id": "empty_plan_fixture",
    "rule_set_version": "test",
    "evaluated_at": 1000.0,
    "requirements": [
        {
            "kind": "required_evidence_present",
            "clause": "FIXTURE.1",
            "entity": "widget_1",
            "evidence_kind": "inspected",
        }
    ],
    "evidence": {
        "FIXTURE.1::widget_1": [
            {
                "entity": "widget_1",
                "attribute": "inspected",
                "value": "true",
                "value_kind": "bool",
                "asserted_by": "test",
                "provenance_class": "attested",
                "asof": 1000.0,
            }
        ]
    },
    "excluded_clauses": [],
    "expected_decide": {"FIXTURE.1::widget_1": {"verdict": "compliant", "clause": "FIXTURE.1"}},
    "expected_plan": {"total_captures": 0, "captures": [], "settled_by": []},
}
