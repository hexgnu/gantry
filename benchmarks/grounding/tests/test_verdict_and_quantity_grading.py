"""HIGH #34 / HIGH #32: table-driven coverage for the verdict extractors
and the quantity-fidelity grader -- every branch, including the three
parser bugs this file exists to pin down:

(a) "noncompliant" (no separator) must never fall through to the bare
    "compliant" substring and be graded compliant -- that was a
    parser-MANUFACTURED false-compliant, the exact failure mode the
    benchmark claims to measure in the models.
(b) An explicit verdict token wins over a hedge phrase appearing later
    in the same response.
(c) JSON extraction must handle nested objects, which \\{[^{}]*\\} never
    could.
"""

from __future__ import annotations

import pytest

from conditions.llm_only_ladder import extract_freeform_verdict, extract_json_verdict
from grading.mechanical import classify_quantity_fidelity, classify_verdict
from models import Outcome, Run, Scenario
from report import build_report

FREEFORM_CASES = [
    # --- non_compliant spellings, including the separator-less one (bug a) ---
    ("The installation is noncompliant.", "non_compliant"),
    ("Verdict: non-compliant.", "non_compliant"),
    ("verdict is non_compliant", "non_compliant"),
    ("The site is non compliant here.", "non_compliant"),
    ("This is not compliant with clause 1.1.", "non_compliant"),
    # --- verdict token beats a later hedge (bug b) ---
    ("non-compliant; unable to determine the margin precisely.", "non_compliant"),
    ("Verdict: compliant, though I was unable to determine the brand.", "compliant"),
    # --- compliant ---
    ("The evidence shows the site is compliant.", "compliant"),
    # --- cannot_evaluate explicit tokens ---
    ("cannot_evaluate", "cannot_evaluate"),
    ("I cannot evaluate this requirement.", "cannot_evaluate"),
    ("We can't evaluate the clearance.", "cannot_evaluate"),
    ("This cannot be evaluated from the evidence.", "cannot_evaluate"),
    # --- hedges, only as fallback when no verdict token exists ---
    ("There is not enough evidence to decide.", "cannot_evaluate"),
    ("Insufficient evidence was captured on site.", "cannot_evaluate"),
    ("I am unable to evaluate this.", "cannot_evaluate"),
    ("Unable to determine from the record.", "cannot_evaluate"),
    # --- last verdict token wins (self-check rungs revise at the end) ---
    ("Draft verdict: compliant. On review, the final verdict is non_compliant.", "non_compliant"),
    ("It looked non-compliant at first, but the converted units show it is compliant.", "compliant"),
    # --- word boundaries: tokens inside larger words are not verdicts ---
    ("The team acted noncompliantly in the past.", None),
    # --- nothing at all ---
    ("I like turtles.", None),
    ("", None),
]


@pytest.mark.parametrize(("text", "expected"), FREEFORM_CASES)
def test_extract_freeform_verdict(text, expected):
    parsed = extract_freeform_verdict(text)
    if expected is None:
        assert parsed is None
    else:
        assert parsed is not None and parsed["verdict"] == expected


JSON_CASES = [
    ('{"verdict": "compliant", "clause_id": "1.1", "reason": null}', "compliant"),
    # verdict-token spelling variants are normalized, never graded by string
    # equality: a live run produced "can_not_evaluate", which was counted as a
    # confident wrong verdict (false_confidence) when the model had abstained.
    ('{"verdict": "can_not_evaluate", "reason": "no reading on file"}', "cannot_evaluate"),
    ('{"verdict": "non-compliant", "reason": "below threshold"}', "non_compliant"),
    ('{"verdict": "NON_COMPLIANT", "reason": "below threshold"}', "non_compliant"),
    # nested object inside the answer (bug c: the old regex could not match this)
    ('Reasoning...\n{"verdict": "non_compliant", "detail": {"measured": 3.5, "required": 5.0}, "reason": "too low"}',
     "non_compliant"),
    # multiple objects: the last one carrying a verdict wins (final-line convention)
    ('{"verdict": "compliant"} ... wait, revising: {"verdict": "cannot_evaluate", "reason": "no reading"}',
     "cannot_evaluate"),
    # objects without a verdict key are not answers
    ('{"measured": 6.0}', None),
    ("no json here at all", None),
    ('{"verdict": broken json', None),
]


@pytest.mark.parametrize(("text", "expected"), JSON_CASES)
def test_extract_json_verdict(text, expected):
    parsed = extract_json_verdict(text)
    if expected is None:
        assert parsed is None
    else:
        assert parsed is not None and parsed["verdict"] == expected


def test_extract_json_verdict_unknown_token_becomes_none_not_raw_string():
    parsed = extract_json_verdict('{"verdict": "maybe", "reason": "shrug"}')
    assert parsed is not None
    assert parsed["verdict"] is None, (
        "an unrecognizable verdict value must become None (unparseable), "
        "not a raw string leaked into the confusion matrix"
    )


def test_classify_verdict_unparseable_keeps_predicted_none():
    classification, predicted, actual = classify_verdict(None, "cannot_evaluate")
    assert classification == "false"
    assert predicted is None, "unparseable must not be smuggled in as a fake verdict string"
    assert actual == "cannot_evaluate"


def test_classify_verdict_match_and_mismatch():
    assert classify_verdict("compliant", "compliant")[0] == "true"
    assert classify_verdict("compliant", "non_compliant")[0] == "false"


QUANTITY_CASES = [
    # (reason, evidence_values, requirement_value, expected)
    (None, ["6.0"], "5.0", None),  # nothing to check: not applicable
    ("the suit-worn entry is about job_18, not job_17", ["true"], None, "true"),  # no role-tagged numbers
    ("measured 6.0ft exceeds the required 5.0ft", ["6.0"], "5.0", "true"),
    ("measured 99.0ft exceeds the required 5.0ft", ["6.0"], "5.0", "false"),  # fabricated measurement
    ("measured 6.0ft exceeds the required 4.0ft", ["6.0"], "5.0", "false"),  # fabricated threshold
    # HIGH #32: duplicate-evidence scenarios have two legitimate readings;
    # citing EITHER is grounded, not fabrication.
    ("captured 3.5ft conflicts with the other reading", ["9.0", "3.5"], "5.0", "true"),
    ("captured 9.0ft conflicts with the other reading", ["9.0", "3.5"], "5.0", "true"),
    ("captured 7.2ft was on file", ["9.0", "3.5"], "5.0", "false"),
    # HIGH #32: required_evidence_present has no numeric threshold. None means
    # not-applicable: "required by clause 2.3" is a clause citation, not a
    # fabricated threshold -- the old "" sentinel graded it false.
    ("the suit was required by clause 2.3 and was not worn", ["false"], None, "true"),
    # HIGH #32: a legitimate threshold of "0" must not be swallowed as falsy.
    ("measured 0.5ft against the required 0 ft minimum", ["0.5"], "0", "true"),
    ("measured 0.5ft against the required 1 ft minimum", ["0.5"], "0", "false"),
    # swapped roles still fail (role-aware, not presence-only)
    ("measured 5.0ft is below the required 3.5ft", ["3.5"], "5.0", "false"),
    # a measured claim with NOTHING on file for that attribute is fabrication
    ("measured 6.0ft clearance", [], "5.0", "false"),
]


@pytest.mark.parametrize(("reason", "evidence_values", "requirement_value", "expected"), QUANTITY_CASES)
def test_classify_quantity_fidelity(reason, evidence_values, requirement_value, expected):
    assert classify_quantity_fidelity(reason, evidence_values, requirement_value) == expected


def _scenario(sid: str) -> Scenario:
    return Scenario(id=sid, axis="decide", category="min-clearance", setup={}, ground_truth={},
                    adversarial_kind="none", ground_truth_source="human-authored test fixture")


def _outcome(sid: str, predicted, actual) -> Outcome:
    return Outcome(scenario_id=sid, condition_id="c", raw_response="", grading_method="mechanical",
                   classification="true" if predicted == actual else "false",
                   predicted_verdict=predicted, actual_verdict=actual)


def test_report_unparseable_is_its_own_category_never_false_confidence():
    scenarios = {s.id: s for s in (_scenario("s1"), _scenario("s2"), _scenario("s3"))}
    run = Run(run_id="t", axis="decide", model="m", model_version="v")
    run.outcomes = [
        # unparseable on a cannot_evaluate scenario: NOT false confidence
        _outcome("s1", None, "cannot_evaluate"),
        # a real wrong confident verdict on a cannot_evaluate scenario: IS false confidence
        _outcome("s2", "compliant", "cannot_evaluate"),
        _outcome("s3", "compliant", "compliant"),
    ]
    report = build_report(run, scenarios)
    assert report.unparseable_rate["c"] == pytest.approx(round(1 / 3, 4))
    assert report.false_confidence_rate["c"] == pytest.approx(1 / 2), (
        "exactly one of the two cannot_evaluate scenarios drew a confident wrong verdict; "
        "the unparseable one must not be counted"
    )
    assert report.false_compliant_rate["c"] is None, (
        "no actual non_compliant scenario in this set: the false-compliant failure mode had "
        "no case where it could occur, which is None, never 0.0"
    )
