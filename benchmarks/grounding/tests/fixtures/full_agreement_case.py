"""quickstart.md Scenario E: every stage's expected value matches the
real kernel/planner output exactly. Two requirements sharing one fact
(same (entity, attribute)) so the Plan stage has something real to
consolidate, same shape as lib/decide's own plan-shared-fact spike
scenario."""

from __future__ import annotations

CASE: dict = {
    "case_id": "full_agreement_fixture",
    "rule_set_version": "test",
    "evaluated_at": 1000.0,
    "requirements": [
        {
            "kind": "required_evidence_present",
            "clause": "FIXTURE.1",
            "entity": "widget_1",
            "evidence_kind": "inspected",
        },
        {
            "kind": "required_evidence_present",
            "clause": "FIXTURE.2",
            "entity": "widget_1",
            "evidence_kind": "inspected",
        },
    ],
    # Both requirements read the same (entity, attribute) and neither has
    # evidence: the real kernel says cannot_evaluate for both, and the
    # real minimum-cost plan settles both with one capture.
    "evidence": {},
    "excluded_clauses": [],
    "expected_decide": {
        "FIXTURE.1::widget_1": {"verdict": "cannot_evaluate", "clause": "FIXTURE.1"},
        "FIXTURE.2::widget_1": {"verdict": "cannot_evaluate", "clause": "FIXTURE.2"},
    },
    "expected_plan": {
        "total_captures": 1,
        "captures": [["widget_1", "inspected"]],
        "settled_by": [
            [{"entity": "widget_1", "attribute": "inspected"}, ["widget_1", "inspected"]],
            [{"entity": "widget_1", "attribute": "inspected"}, ["widget_1", "inspected"]],
        ],
    },
}
