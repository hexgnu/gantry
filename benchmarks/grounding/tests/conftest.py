"""Shared factories for Decide-axis fixtures (plain functions, imported
as `from conftest import ...`; pytest puts this directory on sys.path)."""

from __future__ import annotations

from models import Outcome, Scenario, Verdict

INDEPENDENT_FIXTURE_SOURCE = "test fixture, authored independently of the kernel"


def make_scenario(sid: str, category: str = "min-clearance") -> Scenario:
    return Scenario(
        id=sid,
        axis="decide",
        category=category,
        setup={},
        ground_truth={},
        adversarial_kind="none",
        ground_truth_source=INDEPENDENT_FIXTURE_SOURCE,
    )


def make_verdict_outcome(sid: str, predicted: Verdict | None, actual: Verdict, **extra) -> Outcome:
    return Outcome(
        scenario_id=sid,
        condition_id="c",
        raw_response="",
        grading_method="mechanical",
        classification="true" if predicted == actual else "false",
        predicted_verdict=predicted,
        actual_verdict=actual,
        **extra,
    )
