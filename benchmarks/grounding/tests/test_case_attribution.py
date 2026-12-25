"""The backward-walk attribution mechanism (divergence must be pinned
to the first pipeline stage whose actual result left its own ground
truth, with actual-vs-expected values at that stage) proven in
both directions, plus the three named edge cases (full agreement, empty
plan, inconsistent Case authoring). Each fixture runs through the real
bin/decide/bin/decide-solve kernels via run.run_case, never a mocked
pipeline (specs/005-bench-of-benchmarks/plan.md Known Gap #2: the real
Case's ground truth stays untouched; these are small, independent
fixtures)."""

from __future__ import annotations

from fixtures.both_diverge_case import CASE as BOTH_DIVERGE_CASE
from fixtures.decide_divergence_case import CASE as DECIDE_DIVERGENCE_CASE
from fixtures.empty_plan_case import CASE as EMPTY_PLAN_CASE
from fixtures.full_agreement_case import CASE as FULL_AGREEMENT_CASE
from fixtures.inconsistent_case import CASE as INCONSISTENT_CASE
from fixtures.plan_divergence_case import CASE as PLAN_DIVERGENCE_CASE

from run import run_case


def test_decide_divergence():
    report = run_case(DECIDE_DIVERGENCE_CASE)

    assert report.attribution is not None
    assert report.attribution.attributed_stage == "decide"
    assert report.attribution.requirement_id == "FIXTURE.1::widget_1"
    assert report.attribution.expected == {"verdict": "non_compliant", "clause": "FIXTURE.1"}
    assert report.attribution.actual is not None
    assert report.attribution.actual["verdict"] == "compliant"


def test_both_diverge_attributes_to_decide_not_plan():
    """Adversarially found gap: every other fixture diverges at exactly
    one stage, so a build_case_report that checked plan before decide
    would still pass every one of them. This fixture is wrong at BOTH
    stages: only a correctly decide-first walk attributes to "decide"."""
    report = run_case(BOTH_DIVERGE_CASE)

    decide_outcomes = [o for o in report.stage_outcomes if o.stage == "decide"]
    plan_outcomes = [o for o in report.stage_outcomes if o.stage == "plan"]
    assert not all(o.matched for o in decide_outcomes), "fixture must actually diverge at decide"
    assert not plan_outcomes[0].matched, "fixture must actually diverge at plan too"

    assert report.attribution is not None
    assert report.attribution.attributed_stage == "decide"


def test_plan_divergence():
    report = run_case(PLAN_DIVERGENCE_CASE)

    # Decide's own stage matched its expectation exactly: internal
    # self-consistency with the (wrong) Plan expectation must not mask
    # the real divergence, which is at Plan, not Decide.
    decide_outcomes = [o for o in report.stage_outcomes if o.stage == "decide"]
    assert all(o.matched for o in decide_outcomes)

    assert report.attribution is not None
    assert report.attribution.attributed_stage == "plan"
    assert report.attribution.requirement_id is None
    assert report.attribution.actual is not None
    assert report.attribution.actual["total_captures"] == 1
    assert report.attribution.expected["total_captures"] == 0


def test_full_agreement():
    report = run_case(FULL_AGREEMENT_CASE)

    assert report.attribution is None
    assert report.authoring_errors == []
    assert all(o.matched for o in report.stage_outcomes if not o.blocked)


def test_empty_plan():
    report = run_case(EMPTY_PLAN_CASE)

    plan_outcomes = [o for o in report.stage_outcomes if o.stage == "plan"]
    assert len(plan_outcomes) == 1
    plan_outcome = plan_outcomes[0]
    assert plan_outcome.blocked is False
    assert plan_outcome.actual is not None
    assert plan_outcome.actual["total_captures"] == 0
    assert plan_outcome.matched is True
    assert report.attribution is None


def test_inconsistent_expectations():
    report = run_case(INCONSISTENT_CASE)

    assert report.authoring_errors != []
    assert any("FIXTURE.1::widget_1" in e for e in report.authoring_errors)
