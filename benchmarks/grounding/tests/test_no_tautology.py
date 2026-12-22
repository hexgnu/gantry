"""T037 (SC-008), direction corrected (HIGH #6).

A prior revision asserted decide_kernel must score BELOW 98% on the
unambiguous (adversarial_kind:'none') subset -- red by construction: a
correct kernel scoring 100% on scenarios authored to be unambiguous is
the expected, desirable outcome, so the suite could never be green
while the kernel worked. Perfection on easy cases by the deterministic
subject is not what a tautology looks like.

What a tautology (ground truth secretly derived from the artifact under
test, or scenarios that leak their own answers) WOULD look like: a bare
LLM-only baseline also acing the deliberately adversarial subsets
(unit_variant/boundary_equality/polarity/duplicate_evidence/
wrong_entity) that exist precisely because unaided models get them
wrong. So the checks here are:

1. positive: kernel == 100% on the 'none' subset (a regression in the
   OCaml kernel or scenario authoring shows up here, loudly);
2. alarm: no llm_only_* condition in the committed report-decide.json
   scores >= 98% verdict-correctness across the adversarial subsets;
3. the static independence/coverage checks (ground_truth_source
   attribution, full 5x2 adversarial coverage), which are what actually
   caught ground_truth.reason strings copied from decide.ml's own
   Printf.sprintf templates in an earlier pass.
"""

from __future__ import annotations

import json
from collections import defaultdict
from pathlib import Path

import pytest

from conditions.decide_kernel import DecideKernel
from grading.mechanical import classify_verdict
from scenarios_loader import load_scenarios

EXPECTED_ADVERSARIAL_KINDS = {"unit_variant", "boundary_equality", "polarity", "duplicate_evidence", "wrong_entity"}
EXPECTED_REQUIREMENT_KINDS = {"min_clearance", "required_evidence_present"}
TAUTOLOGY_ALARM_SCORE = 0.98
REPORT_PATH = Path(__file__).resolve().parent.parent / "report-decide.json"


def test_ground_truth_independently_authored():
    scenarios = load_scenarios("decide")
    assert len(scenarios) >= 12, "FR-017 requires 12+ seed scenarios"
    for s in scenarios:
        assert s.ground_truth_source, f"{s.id}: missing ground_truth_source"
        # Require an explicit "human-authored" attribution up front, not merely
        # the substring "human" appearing anywhere -- a source like "derived
        # from decide.ml, human reviewed afterward" contains "human" too, but
        # its substantive authority is still the kernel under test.
        assert s.ground_truth_source.lower().startswith("human-authored"), (
            f"{s.id}: ground_truth_source does not start with an explicit 'human-authored' attribution "
            "-- ground truth must be traceable to a source distinct from decide.ml, not merely avoid "
            "mentioning it (FR-017)"
        )


def test_adversarial_coverage_is_complete():
    scenarios = load_scenarios("decide")
    seen = {(s.setup["requirement"]["kind"], s.adversarial_kind) for s in scenarios}
    for req_kind in EXPECTED_REQUIREMENT_KINDS:
        for adv_kind in EXPECTED_ADVERSARIAL_KINDS:
            assert (req_kind, adv_kind) in seen, (
                f"missing adversarial coverage: {req_kind} x {adv_kind} -- "
                "without full 5x2 coverage, a clean score proves nothing (FR-017)"
            )


def test_kernel_is_perfect_on_unambiguous_scenarios():
    """The positive assertion SC-008's old ceiling check inverted: the 'none'
    subset is authored to be unambiguous, so a correct deterministic kernel
    scoring anything under 100% there is a kernel or scenario regression --
    e.g. an OCaml hardening change silently altering scenario behavior."""
    scenarios = [s for s in load_scenarios("decide") if s.adversarial_kind == "none"]
    assert scenarios, "no adversarial_kind:'none' scenarios found"
    kernel = DecideKernel()
    wrong = []
    for scenario in scenarios:
        resp = kernel.run(scenario)
        classification, predicted, actual = classify_verdict(resp.verdict, scenario.ground_truth["verdict"])
        if classification != "true":
            wrong.append(f"{scenario.id}: predicted {predicted}, expected {actual}")
    assert not wrong, (
        "decide_kernel missed unambiguous scenario(s) -- a kernel/scenario regression, not noise:\n"
        + "\n".join(wrong)
    )


def test_llm_only_does_not_ace_adversarial_subsets():
    """The tautology alarm pointed in the direction a tautology actually
    fires: if a bare LLM-only rung ALSO scores >=98% verdict-correctness
    across the adversarial subsets in the published report, suspect that
    ground truth leaks into the scenarios (or was derived from the subject)
    rather than concluding the baseline solved adversarial grounding."""
    if not REPORT_PATH.exists():
        pytest.skip("no committed report-decide.json yet -- run `python run.py --axis decide` first")
    run_data = json.loads(REPORT_PATH.read_text())["run"]
    adversarial_ids = {s.id for s in load_scenarios("decide") if s.adversarial_kind != "none"}
    results_by_condition: dict[str, list[bool]] = defaultdict(list)
    for outcome in run_data["outcomes"]:
        if outcome["condition_id"].startswith("llm_only_") and outcome["scenario_id"] in adversarial_ids:
            results_by_condition[outcome["condition_id"]].append(outcome["classification"] == "true")
    assert results_by_condition, "report-decide.json contains no llm_only outcomes on adversarial scenarios"
    for condition_id, results in sorted(results_by_condition.items()):
        score = sum(results) / len(results)
        assert score < TAUTOLOGY_ALARM_SCORE, (
            f"{condition_id} scored {score:.0%} ({sum(results)}/{len(results)}) on the adversarial subsets -- "
            "a bare LLM baseline acing the deliberately-hard cases is what a ground-truth leak/tautology "
            "looks like (SC-008): audit scenario authorship before publishing"
        )


def test_cannot_evaluate_case_present_per_requirement_kind():
    scenarios = load_scenarios("decide")
    for req_kind in EXPECTED_REQUIREMENT_KINDS:
        assert any(
            s.setup["requirement"]["kind"] == req_kind and s.ground_truth["verdict"] == "cannot_evaluate"
            for s in scenarios
        ), f"{req_kind}: no scenario with missing-evidence -> cannot_evaluate ground truth (T019)"
