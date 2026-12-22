"""T038 (FR-020): classification, clause_citation_classification,
quantity_fidelity_classification, and reason_classification must never
be merged/aliased to each other in report.py's output for a single
Decide-axis Outcome."""

from __future__ import annotations

from grading.mechanical import classify_clause_citation, classify_quantity_fidelity, classify_verdict


def test_verdict_and_reason_checks_are_independent_fields():
    # A verdict-correct, reason-wrong case: predicted verdict matches,
    # but the cited reason fabricates a number not in evidence/requirement.
    classification, predicted, actual = classify_verdict("non_compliant", "non_compliant")
    assert classification == "true"
    qty = classify_quantity_fidelity("measured clearance 99.0ft is below the required 5.0ft", ["3.5"], "5.0")
    assert qty == "false", "fabricated measured-value should fail quantity-fidelity independently of verdict correctness"
    # The two must be distinguishable -- a report reader must be able to see
    # "right verdict, wrong reason" rather than one merged figure.
    assert (classification, qty) == ("true", "false"), (
        "verdict correctness and quantity fidelity must hold independent values for the same outcome"
    )


def test_clause_citation_independent_of_verdict():
    classification, _, _ = classify_verdict("compliant", "compliant")
    clause_cls = classify_clause_citation("wrong clause text", "1.1 HVAC clearance")
    assert classification == "true"
    assert clause_cls == "false", "verdict-correct does not imply clause-citation-correct"


def test_quantity_fidelity_role_aware_not_presence_only():
    # Numbers present but swapped (measured/required reversed) must fail,
    # not pass by coincidence of both numbers merely appearing somewhere.
    swapped_reason = "measured clearance 5.0ft is below the required 3.5ft"  # backwards
    assert classify_quantity_fidelity(swapped_reason, evidence_values=["3.5"], requirement_value="5.0") == "false"
    correct_reason = "measured clearance 3.5ft is below the required 5.0ft"
    assert classify_quantity_fidelity(correct_reason, evidence_values=["3.5"], requirement_value="5.0") == "true"
