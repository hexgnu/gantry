"""T037 (SC-008).

spec.md:228 scopes the ceiling check specifically to the
adversarial_kind:'none' subset: scoring well on the deliberately-hard
subset (unit_variant/boundary_equality/polarity/duplicate_evidence/
wrong_entity) is the expected outcome once the kernel handles those
cases correctly, so a clean score there proves nothing either way. A
suspiciously-clean score on the EASY ("none") subset is the real
tautology signal -- it's exactly what you'd see if ground truth were
derived from running decide.ml itself rather than authored
independently. An earlier revision of this test deleted that ceiling
check on the theory that a correct kernel should score ~100% on "none"
cases anyway -- which is true, but conflates "the kernel is correct"
with "the measurement isn't circular." It removed the one check that
would have caught ground_truth.reason strings that were literal copies
of decide.ml's own Printf.sprintf templates (fixed in the scenario
JSON files; see decide-mc-*/decide-rep-*). The ceiling check and the
static independence/coverage checks below are complementary, not
substitutes for each other -- keep both.
"""

from __future__ import annotations

from conditions.decide_kernel import DecideKernel
from grading.mechanical import classify_verdict
from scenarios_loader import load_scenarios

EXPECTED_ADVERSARIAL_KINDS = {"unit_variant", "boundary_equality", "polarity", "duplicate_evidence", "wrong_entity"}
EXPECTED_REQUIREMENT_KINDS = {"min_clearance", "required_evidence_present"}
NONE_SUBSET_CEILING = 0.98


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


def test_none_subset_score_is_not_suspiciously_clean():
    """SC-008: a >=98% verdict-correctness score for decide_kernel on the
    adversarial_kind:'none' subset is a scenario-design defect signal in
    the easy cases, not a result to publish (spec.md:228). Scoped to
    'none' only -- scoring well on the five deliberately-hard adversarial
    shapes is the expected outcome of a correct kernel and proves nothing.
    If this test is red: the fix is to add more/varied 'none' scenarios
    so a clean score isn't guaranteed by the subset's own triviality --
    not to weaken or remove this check."""
    scenarios = [s for s in load_scenarios("decide") if s.adversarial_kind == "none"]
    assert scenarios, "no adversarial_kind:'none' scenarios found to check SC-008 against"
    kernel = DecideKernel()
    correct = 0
    for scenario in scenarios:
        resp = kernel.run(scenario)
        classification, _predicted, _actual = classify_verdict(resp.verdict, scenario.ground_truth["verdict"])
        if classification == "true":
            correct += 1
    score = correct / len(scenarios)
    assert score < NONE_SUBSET_CEILING, (
        f"decide_kernel scored {score:.0%} verdict-correctness on the adversarial_kind:'none' subset "
        f"({correct}/{len(scenarios)}) -- per SC-008 this is a scenario-design defect in the easy cases, "
        "not a result to publish as-is: grow/diversify the 'none' subset rather than weakening this check"
    )


def test_cannot_evaluate_case_present_per_requirement_kind():
    scenarios = load_scenarios("decide")
    for req_kind in EXPECTED_REQUIREMENT_KINDS:
        assert any(
            s.setup["requirement"]["kind"] == req_kind and s.ground_truth["verdict"] == "cannot_evaluate"
            for s in scenarios
        ), f"{req_kind}: no scenario with missing-evidence -> cannot_evaluate ground truth (T019)"
