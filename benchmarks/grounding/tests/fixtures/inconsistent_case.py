"""spec.md's first Edge Case: a Case whose own authored expectations
contradict each other. expected_decide marks the requirement
"compliant" (already decided: real evidence backs this, so the Decide
stage itself matches cleanly), but expected_plan nonetheless references
that same (entity, attribute) as settled/captured, as if it were still
open. A Case-authoring error, not a kernel-divergence case."""

from __future__ import annotations

CASE: dict = {
    "case_id": "inconsistent_fixture",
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
    # Already decided: the real kernel agrees, "compliant".
    "expected_decide": {"FIXTURE.1::widget_1": {"verdict": "compliant", "clause": "FIXTURE.1"}},
    # Contradiction: this (entity, attribute) is already decided above,
    # so it has no business appearing here as settled/open.
    "expected_plan": {
        "total_captures": 1,
        "captures": [["widget_1", "inspected"]],
        "settled_by": [[{"entity": "widget_1", "attribute": "inspected"}, ["widget_1", "inspected"]]],
    },
}
