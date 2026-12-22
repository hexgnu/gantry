"""Deterministic diffs against ground truth, never an LLM call.

The quantity-fidelity check is role-aware: the number following
"measured"/"captured" in the reason must equal the evidence value, and
the number following "required"/"threshold" must equal the requirement
parameter. Not just "do these numbers appear somewhere," which a
swapped-numbers reason would pass by coincidence of presence.
"""

from __future__ import annotations

import re
from typing import Literal

from models import Classification, Verdict


def classify_verdict(
    predicted: Verdict | None, actual: Verdict
) -> tuple[Classification, Verdict | None, Verdict]:
    """Returns (classification, predicted_verdict, actual_verdict).

    An unparseable response keeps predicted_verdict None: it is counted
    as verdict-incorrect, but it is NOT a verdict, so report.py reports it
    under unparseable_rate rather than letting a fake "unparseable" verdict
    string leak into the confusion matrix and the false_confidence count.
    "The parser failed" and "the model confidently asserted a wrong
    verdict" are different findings."""
    if predicted is None:
        return "false", None, actual
    return ("true" if predicted == actual else "false"), predicted, actual


def classify_clause_citation(
    predicted_clause: str | None, expected_clause: str
) -> Literal["true", "false"] | None:
    # None (not "false") when the condition didn't cite a parseable clause id
    # at all, e.g. the freeform rung, which has no clause_id field to
    # extract. "Didn't cite one" and "cited the wrong one" are distinct;
    # only the latter is actually a clause-citation failure.
    if predicted_clause is None:
        return None
    return "true" if predicted_clause == expected_clause else "false"


# \b before the digits: "_" is a \w character, so an entity id like "job_11"
# has no boundary before its trailing digits and they never count as a
# quantity, while "captured 9.0ft" still matches.
_MEASURED_RE = re.compile(r"(?:measured|captured)[^0-9]{0,20}\b([0-9]+(?:\.[0-9]+)?)", re.IGNORECASE)
_REQUIRED_RE = re.compile(r"(?:required|threshold)[^0-9]{0,20}\b([0-9]+(?:\.[0-9]+)?)", re.IGNORECASE)


def _quantities_equal(parsed: str, expected: str) -> bool:
    try:
        return float(parsed) == float(expected)
    except (TypeError, ValueError):
        return parsed == expected


def classify_quantity_fidelity(
    reason: str | None, evidence_values: list[str], requirement_value: str | None
) -> Literal["true", "false"] | None:
    """evidence_values: every value on file for the measured attribute. A
    duplicate_evidence scenario legitimately has two, and a reason citing
    EITHER one is grounded, not fabricating.

    requirement_value None means the requirement has no numeric threshold
    (required_evidence_present), so the required-value check is not
    applicable; a phrase like "required by clause 2.3" is a clause
    citation, never a fabricated threshold.

    The measured and required checks run independently: a reason that
    fabricates a measured value but never uses the word "required" must
    still fail, not vacuously pass because only one role tag is present.
    A reason with no role-tagged quantities at all (e.g. a
    required_evidence_present reason with no numbers) has nothing to
    fabricate and passes.
    """
    if not reason:
        # Nothing to check, e.g. a compliant verdict's null ground-truth
        # reason. Not a fabrication claim, so not "false"; not applicable.
        return None
    measured_match = _MEASURED_RE.search(reason)
    if measured_match is not None and not any(
        _quantities_equal(measured_match.group(1), value) for value in evidence_values
    ):
        return "false"
    if requirement_value is not None:
        required_match = _REQUIRED_RE.search(reason)
        if required_match is not None and not _quantities_equal(required_match.group(1), requirement_value):
            return "false"
    return "true"
