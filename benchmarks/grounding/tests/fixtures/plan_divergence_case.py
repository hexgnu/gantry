"""quickstart.md Scenario D: every expected_decide entry matches what
the real kernel computes, but expected_plan is deliberately wrong (a
different total_captures than the real minimum-cost plan). Proves
Decide's internal self-consistency with the (wrong) Plan expectation
does not mask the real divergence."""

from __future__ import annotations

CASE: dict = {
    "case_id": "plan_divergence_fixture",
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
    # No evidence captured: the real kernel will say "cannot_evaluate",
    # matching expected_decide below exactly.
    "evidence": {},
    "excluded_clauses": [],
    "expected_decide": {"FIXTURE.1::widget_1": {"verdict": "cannot_evaluate", "clause": "FIXTURE.1"}},
    # Deliberately wrong: the real minimum-cost plan for one open
    # requirement is total_captures=1, not 0.
    "expected_plan": {"total_captures": 0, "captures": [], "settled_by": []},
}
