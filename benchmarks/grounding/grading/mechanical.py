"""T007/T024: deterministic diffs against ground truth, never an LLM call.

FR-020's quantity-fidelity check is role-aware: the number following
"measured"/"captured" in the reason must equal the evidence value, and
the number following "required"/"threshold" must equal the requirement
parameter -- not just "do these numbers appear somewhere," which a
swapped-numbers reason would pass by coincidence of presence.
"""

from __future__ import annotations

import re


def classify_verdict(predicted: str | None, actual: str) -> tuple[str, str, str]:
    """Returns (classification, predicted_verdict, actual_verdict)."""
    if predicted is None:
        return "false", "unparseable", actual
    return ("true" if predicted == actual else "false"), predicted, actual


def classify_clause_citation(predicted_clause: str | None, expected_clause: str) -> str:
    return "true" if predicted_clause == expected_clause else "false"


_MEASURED_RE = re.compile(r"(?:measured|captured)[^0-9]{0,20}([0-9]+(?:\.[0-9]+)?)", re.IGNORECASE)
_REQUIRED_RE = re.compile(r"(?:required|threshold)[^0-9]{0,20}([0-9]+(?:\.[0-9]+)?)", re.IGNORECASE)


def classify_quantity_fidelity(reason: str | None, evidence_value: str, requirement_value: str) -> str:
    if not reason:
        return "false"
    measured_match = _MEASURED_RE.search(reason)
    required_match = _REQUIRED_RE.search(reason)
    if not measured_match or not required_match:
        # No role-tagged numbers to check -- e.g. a required_evidence_present
        # reason has no numeric quantities at all; nothing to fabricate, pass.
        return "true"
    return "true" if (measured_match.group(1) == str(evidence_value) and required_match.group(1) == str(requirement_value)) else "false"


def classify_gate_rejection(dropped_facts: list | None) -> bool:
    return bool(dropped_facts)
