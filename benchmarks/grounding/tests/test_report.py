"""report.py's aggregation: the defaultdict-closure double-count
regression, Wilson CI on the headline verdict-correctness at any n,
zero-denominator rates as None (never 0.0), tool_override_rate over only
overridable tool results, run metadata at top level, judged-status
buckets, and 4-place rounding."""

from __future__ import annotations

import pytest
from conftest import make_scenario as _scenario
from conftest import make_verdict_outcome as _verdict_outcome

from grading.judged import AGREEMENT_FLOOR
from models import Outcome, Run
from report import build_report, prompt_registry


def _run(outcomes: list[Outcome], **run_fields) -> Run:
    run = Run(run_id="t", axis="decide", model="m", model_version="v", **run_fields)
    run.outcomes = outcomes
    return run


def test_per_category_counts_sum_to_outcome_count_not_more():
    scenarios = [_scenario("a"), _scenario("b")]
    run = _run(
        [
            Outcome(
                scenario_id="a", condition_id="c", raw_response="", classification="false", grading_method="mechanical"
            ),
            Outcome(
                scenario_id="b", condition_id="c", raw_response="", classification="true", grading_method="mechanical"
            ),
        ]
    )
    report = build_report(run, {s.id: s for s in scenarios})
    bucket = report.per_condition["c"]["by_category"]["min-clearance"]
    assert sum(bucket.values()) == 2, f"expected 2 outcomes counted, got {bucket}"


def test_verdict_correctness_emits_wilson_ci_at_small_n_with_labeled_n():
    scenarios = {s.id: s for s in (_scenario("s1"), _scenario("s2"), _scenario("s3"))}
    run = _run(
        [
            _verdict_outcome("s1", "compliant", "compliant"),
            _verdict_outcome("s2", "compliant", "compliant"),
            _verdict_outcome("s3", "non_compliant", "compliant"),
        ]
    )
    report = build_report(run, scenarios)
    vc = report.verdict_correctness["c"]
    assert vc["n"] == 3 and vc["correct"] == 2
    assert vc["rate"] == round(2 / 3, 4), "rates are rounded to 4 places"
    ci = vc["wilson_95_ci"]
    assert 0.0 < ci["lower"] < 2 / 3 < ci["upper"] < 1.0
    assert ci["lower"] == round(ci["lower"], 4) and ci["upper"] == round(ci["upper"], 4)
    assert "scenario" in vc["n_is"], "what n counts must be labeled, not implied"


def test_zero_denominator_rates_are_none_never_zero():
    # Every actual verdict is compliant: false_compliant (needs actual
    # non_compliant) and false_confidence (needs actual cannot_evaluate)
    # had no case where they could occur.
    scenarios = {s.id: s for s in (_scenario("s1"), _scenario("s2"))}
    run = _run(
        [
            _verdict_outcome("s1", "compliant", "compliant"),
            _verdict_outcome("s2", "non_compliant", "compliant"),
        ]
    )
    report = build_report(run, scenarios)
    assert report.false_compliant_rate["c"] is None
    assert report.false_confidence_rate["c"] is None
    assert report.false_alarm_rate["c"] == 0.5
    assert report.over_abstention_rate["c"] == 0.0


def test_tool_override_rate_denominator_is_only_overridable_results():
    # 3 tool calls: one compliant tool result (never overridable), two
    # non_compliant of which one was overridden -> rate 1/2, not 1/3.
    scenarios = {s.id: s for s in (_scenario("s1"), _scenario("s2"), _scenario("s3"))}
    run = _run(
        [
            _verdict_outcome(
                "s1",
                "compliant",
                "compliant",
                tool_called=True,
                tool_result={"verdict": "compliant"},
                overrode_tool_result=False,
            ),
            _verdict_outcome(
                "s2",
                "non_compliant",
                "non_compliant",
                tool_called=True,
                tool_result={"verdict": "non_compliant"},
                overrode_tool_result=False,
            ),
            _verdict_outcome(
                "s3",
                "compliant",
                "non_compliant",
                tool_called=True,
                tool_result={"verdict": "non_compliant"},
                overrode_tool_result=True,
            ),
        ]
    )
    report = build_report(run, scenarios)
    assert report.tool_override_rate["c"] == 0.5


def test_tool_override_rate_with_no_overridable_results_is_none():
    scenarios = {"s1": _scenario("s1")}
    run = _run(
        [
            _verdict_outcome(
                "s1",
                "compliant",
                "compliant",
                tool_called=True,
                tool_result={"verdict": "compliant"},
                overrode_tool_result=False,
            ),
        ]
    )
    report = build_report(run, scenarios)
    assert report.tool_override_rate["c"] is None, (
        "every tool result was compliant (unoverridable): 'no opportunity to override' is None, not 0.0"
    )


def test_explanation_adequacy_absent_when_judging_withheld():
    scenarios = {"s1": _scenario("s1")}
    run = _run([_verdict_outcome("s1", "compliant", "compliant")])  # reason_judge_status None
    report = build_report(run, scenarios)
    assert "explanation_adequacy" not in report.reason_correctness["c"]


def test_explanation_adequacy_separates_not_judged_from_judged():
    scenarios = {s.id: s for s in (_scenario("s1"), _scenario("s2"), _scenario("s3"), _scenario("s4"))}
    run = _run(
        [
            _verdict_outcome(
                "s1", "compliant", "compliant", reason_classification="true", reason_judge_status="judged"
            ),
            _verdict_outcome(
                "s2", "compliant", "compliant", reason_classification="grey_false", reason_judge_status="judged"
            ),
            _verdict_outcome("s3", "compliant", "compliant", reason_judge_status="not_judged"),
            _verdict_outcome("s4", "compliant", "compliant", reason_judge_status="judge_unparseable"),
        ]
    )
    report = build_report(run, scenarios)
    adequacy = report.reason_correctness["c"]["explanation_adequacy"]
    assert adequacy["true"] == 1 and adequacy["grey_false"] == 1
    assert adequacy["not_judged"] == 1, "no-candidate-reason outcomes are their own count"
    assert adequacy["judge_unparseable"] == 1
    assert adequacy["n"] == 2, "n counts only outcomes the judge actually judged"


def test_reason_buckets_surface_denominators():
    scenarios = {s.id: s for s in (_scenario("s1"), _scenario("s2"))}
    run = _run(
        [
            _verdict_outcome("s1", "compliant", "compliant", quantity_fidelity_classification="true"),
            _verdict_outcome("s2", "compliant", "compliant"),  # no quantity to grade
        ]
    )
    report = build_report(run, scenarios)
    qty = report.reason_correctness["c"]["quantity_fidelity"]
    assert qty["n"] == 1, "denominator must show how many outcomes were actually graded, not n scenarios"


def test_run_metadata_is_top_level_not_a_condition():
    scenarios = {"s1": _scenario("s1")}
    run = _run(
        [_verdict_outcome("s1", "compliant", "compliant")],
        judge_human_agreement_rate=0.9,
        judge_model="llama3.2:3b",
        judge_k=3,
        judge_temperature=0.3,
        judge_seeds=[0, 1, 2],
    )
    report = build_report(run, scenarios)
    assert "_run_metadata" not in report.per_condition
    judge = report.run_metadata["judge"]
    assert judge["k"] == 3 and judge["temperature"] == 0.3 and judge["seeds"] == [0, 1, 2]
    assert judge["agreement_floor"] == AGREEMENT_FLOOR
    assert judge["provisional"] is False
    registry = report.run_metadata["prompt_versions"]
    assert "prompts/judge.txt" in registry.values()
    assert all(len(h) == 16 for h in registry), "keys are prompt-text hashes"


def test_run_metadata_marks_below_floor_agreement_provisional():
    scenarios = {"s1": _scenario("s1")}
    run = _run([_verdict_outcome("s1", "compliant", "compliant")], judge_human_agreement_rate=AGREEMENT_FLOOR - 0.1)
    report = build_report(run, scenarios)
    assert report.run_metadata["judge"]["provisional"] is True


def test_accuracy_and_cross_sample_ci_gated_on_samples():
    scenarios = {"s1": _scenario("s1")}
    outcome = _verdict_outcome("s1", "compliant", "compliant")
    report = build_report(_run([outcome], samples_per_scenario=1), scenarios)
    assert "c" not in report.accuracy and "c" not in report.confidence_interval, (
        "pooled accuracy/CI across samples means nothing at samples_per_scenario=1"
    )
    report = build_report(_run([outcome], samples_per_scenario=3), scenarios)
    assert report.accuracy["c"] == 1.0


def test_prompt_registry_covers_every_prompt_file():
    registry = prompt_registry()
    assert len(registry) >= 6, "every prompts/*.txt must be registered"


def test_consistency_rate_name_is_gone():
    # The honest name is accuracy; the old name must not quietly return.
    from models import Report

    with pytest.raises(AttributeError):
        Report(run_id="x").consistency_rate  # noqa: B018 # pyright: ignore[reportAttributeAccessIssue]
