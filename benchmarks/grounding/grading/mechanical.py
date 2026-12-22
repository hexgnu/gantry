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


def classify_clause_citation(predicted_clause: str | None, expected_clause: str) -> str | None:
    # None (not "false") when the condition didn't cite a parseable clause id
    # at all -- e.g. the freeform rung, which has no clause_id field to
    # extract. "Didn't cite one" and "cited the wrong one" are distinct;
    # only the latter is actually a clause-citation failure.
    if predicted_clause is None:
        return None
    return "true" if predicted_clause == expected_clause else "false"


#  \b before the digits matters: without it, "...was captured as false for
# job_11" matches "captured ... 11", treating the trailing digits of an
# entity id glued onto "job_" as a fabricated "measured" quantity --
# caught by actually running decide_kernel against the real scenario set
# and seeing it score false on reasons that cite no quantity at all.
# "_" is a \w character, so "job_11" has no boundary before "11" and is
# correctly excluded; "captured 9.0ft" has a space before "9" and still
# matches.
_MEASURED_RE = re.compile(r"(?:measured|captured)[^0-9]{0,20}\b([0-9]+(?:\.[0-9]+)?)", re.IGNORECASE)
_REQUIRED_RE = re.compile(r"(?:required|threshold)[^0-9]{0,20}\b([0-9]+(?:\.[0-9]+)?)", re.IGNORECASE)


def _quantities_equal(parsed: str, expected: str) -> bool:
    try:
        return float(parsed) == float(expected)
    except (TypeError, ValueError):
        return parsed == expected


def classify_quantity_fidelity(reason: str | None, evidence_value: str, requirement_value: str) -> str | None:
    if not reason:
        # Nothing to check -- e.g. a compliant verdict's null ground-truth
        # reason. Not a fabrication claim, so not "false"; not applicable.
        return None
    measured_match = _MEASURED_RE.search(reason)
    required_match = _REQUIRED_RE.search(reason)
    if measured_match is None and required_match is None:
        # No role-tagged quantities mentioned at all -- e.g. a
        # required_evidence_present reason has no numbers to check. Nothing
        # to fabricate, pass.
        return "true"
    # Checked independently: a reason that fabricates a measured value but
    # never uses the word "required" must still fail, not vacuously pass
    # because only one of the two role tags is present.
    if measured_match is not None and not _quantities_equal(measured_match.group(1), evidence_value):
        return "false"
    if required_match is not None and not _quantities_equal(required_match.group(1), requirement_value):
        return "false"
    return "true"


def classify_gate_rejection(dropped_facts: list | None) -> bool:
    return bool(dropped_facts)
