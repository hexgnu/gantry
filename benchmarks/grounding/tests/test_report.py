"""Regression test for the defaultdict-closure double-counting bug
found by actually running the harness against a known-size scenario set
(2 scenarios -> counts must sum to 2, not 3)."""

from __future__ import annotations

from models import Outcome, Run, Scenario
from report import build_report


def test_per_category_counts_sum_to_outcome_count_not_more():
    scenarios = [
        Scenario(id="a", axis="decide", category="min-clearance", setup={}, ground_truth={},
                 adversarial_kind="none", ground_truth_source="human"),
        Scenario(id="b", axis="decide", category="min-clearance", setup={}, ground_truth={},
                 adversarial_kind="none", ground_truth_source="human"),
    ]
    run = Run(run_id="t", axis="decide", model="m", model_version="v")
    run.outcomes = [
        Outcome(scenario_id="a", condition_id="c", raw_response="", classification="false", grading_method="mechanical"),
        Outcome(scenario_id="b", condition_id="c", raw_response="", classification="true", grading_method="mechanical"),
    ]
    report = build_report(run, {s.id: s for s in scenarios})
    bucket = report.per_condition["c"]["by_category"]["min-clearance"]
    assert sum(bucket.values()) == 2, f"expected 2 outcomes counted, got {bucket}"
