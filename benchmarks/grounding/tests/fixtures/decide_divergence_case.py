"""quickstart.md Scenario C: one requirement whose authored
expected_decide verdict is deliberately wrong relative to what the real
kernel computes from the Case's own evidence. Minimal, independent of
hvac_cits_115 (plan.md Known Gap #2: never mutate the real Case's
ground truth to manufacture a divergence)."""

from __future__ import annotations

CASE: dict = {
    "case_id": "decide_divergence_fixture",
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
        # The real kernel will compute "compliant" from this evidence.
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
    # Deliberately wrong: the real kernel will say "compliant".
    "expected_decide": {"FIXTURE.1::widget_1": {"verdict": "non_compliant", "clause": "FIXTURE.1"}},
    "expected_plan": {"total_captures": 0, "captures": [], "settled_by": []},
}
