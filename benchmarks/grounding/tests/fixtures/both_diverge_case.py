"""Closes a real test-coverage gap found by adversarial review: every
other fixture diverges at exactly one stage, so swapping build_case_report's
decide-before-plan check order left every existing test passing
unchanged: the "first in pipeline order" claim was asserted in a
comment but never actually exercised. This Case authors BOTH
expected_decide and expected_plan wrong relative to the real kernel, so
only a correctly decide-first walk attributes to "decide"; a plan-first
walk would (wrongly) attribute to "plan" instead."""

from __future__ import annotations

CASE: dict = {
    "case_id": "both_diverge_fixture",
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
    # No evidence captured: the real kernel says "cannot_evaluate".
    "evidence": {},
    "excluded_clauses": [],
    # Deliberately wrong: the real kernel says "cannot_evaluate", not "compliant".
    "expected_decide": {"FIXTURE.1::widget_1": {"verdict": "compliant", "clause": "FIXTURE.1"}},
    # Also deliberately wrong: the real minimum-cost plan for one open
    # requirement is total_captures=1, not 5.
    "expected_plan": {"total_captures": 5, "captures": [], "settled_by": []},
}
