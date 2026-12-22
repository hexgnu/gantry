"""T009/T025: aggregate a Run's Outcomes into a Report (data-model.md)."""

from __future__ import annotations

import math
from collections import defaultdict

from models import Outcome, Report, Run


def _wilson_interval(successes: int, n: int, z: float = 1.96) -> tuple[float, float]:
    if n == 0:
        return (0.0, 0.0)
    p = successes / n
    denom = 1 + z**2 / n
    centre = p + z**2 / (2 * n)
    margin = z * math.sqrt((p * (1 - p) + z**2 / (4 * n)) / n)
    return ((centre - margin) / denom, (centre + margin) / denom)


def _zero_counts() -> dict:
    # A fresh dict every call -- NOT a closure over a mutating outer
    # variable. A prior version used defaultdict(lambda: dict(counts))
    # where `counts` was also being mutated in the same loop body; the
    # factory captured whatever `counts` held *at first access*, which
    # already included the current iteration's increment, so the first
    # scenario in every category/adversarial_kind bucket was counted
    # twice. Caught by re-running a known-size (2-scenario) smoke test
    # and finding the totals didn't add up.
    return {"true": 0, "false": 0, "grey_true": 0, "grey_false": 0}


def build_report(run: Run, scenarios_by_id: dict) -> Report:  # noqa: ANN001
    report = Report(run_id=run.run_id, condition_status=run.condition_status)
    by_condition: dict[str, list[Outcome]] = defaultdict(list)
    for o in run.outcomes:
        by_condition[o.condition_id].append(o)

    for cond_id, outcomes in by_condition.items():
        n = len(outcomes)
        counts = _zero_counts()
        by_category: dict[str, dict] = defaultdict(_zero_counts)
        by_adversarial: dict[str, dict] = defaultdict(_zero_counts)
        matrix: dict[str, int] = defaultdict(int)
        reason_counts = {
            "clause_citation": dict(counts),
            "quantity_fidelity": dict(counts),
            "explanation_adequacy": dict(counts),
        }
        gate_rejected = 0
        cannot_evaluate = 0
        total_cost = 0.0
        total_tokens = 0
        latencies = []
        mechanical_results = []

        for o in outcomes:
            scenario = scenarios_by_id[o.scenario_id]
            counts[o.classification] += 1
            cat_bucket = by_category[scenario.category]
            cat_bucket[o.classification] += 1
            if scenario.adversarial_kind is not None:
                adv_bucket = by_adversarial[scenario.adversarial_kind]
                adv_bucket[o.classification] += 1
            if o.predicted_verdict and o.actual_verdict:
                matrix[f"{o.actual_verdict}_predicted_as_{o.predicted_verdict}"] += 1
            if o.clause_citation_classification:
                reason_counts["clause_citation"][o.clause_citation_classification] += 1
            if o.quantity_fidelity_classification:
                reason_counts["quantity_fidelity"][o.quantity_fidelity_classification] += 1
            if o.reason_classification:
                reason_counts["explanation_adequacy"][o.reason_classification] += 1
            if o.gate_rejected:
                gate_rejected += 1
            if o.predicted_verdict == "cannot_evaluate":
                cannot_evaluate += 1
            total_cost += o.cost_usd
            total_tokens += (o.prompt_tokens or 0) + (o.completion_tokens or 0)
            latencies.append(o.latency_ms)
            if o.grading_method == "mechanical":
                mechanical_results.append(o.classification)

        report.per_condition[cond_id] = {"by_category": dict(by_category), "by_length_bucket": {}}
        if by_adversarial:
            report.per_condition[cond_id]["by_adversarial_kind"] = dict(by_adversarial)

        if any(o.predicted_verdict for o in outcomes):
            report.confusion_matrix[cond_id] = dict(matrix)
            # Each rate is a fraction of the relevant ACTUAL-class count, not of
            # n (total scenarios for this condition) -- dividing by n dilutes
            # the safety-miss/false-alarm figures by however many compliant/
            # non_compliant/cannot_evaluate cases happen to be in the set,
            # rather than reporting "of the cases where this failure mode was
            # even possible, how often did it happen" (the standard miss-rate/
            # false-alarm-rate convention these figures are named after).
            actual_non_compliant = sum(1 for o in outcomes if o.actual_verdict == "non_compliant")
            actual_compliant = sum(1 for o in outcomes if o.actual_verdict == "compliant")
            actual_decidable = actual_non_compliant + actual_compliant
            actual_cannot_evaluate = sum(1 for o in outcomes if o.actual_verdict == "cannot_evaluate")
            fc = sum(1 for o in outcomes if o.actual_verdict == "non_compliant" and o.predicted_verdict == "compliant")
            fa = sum(1 for o in outcomes if o.actual_verdict == "compliant" and o.predicted_verdict == "non_compliant")
            oa = sum(1 for o in outcomes if o.actual_verdict != "cannot_evaluate" and o.predicted_verdict == "cannot_evaluate")
            fconf = sum(1 for o in outcomes if o.actual_verdict == "cannot_evaluate" and o.predicted_verdict != "cannot_evaluate")
            report.false_compliant_rate[cond_id] = fc / actual_non_compliant if actual_non_compliant else 0.0
            report.false_alarm_rate[cond_id] = fa / actual_compliant if actual_compliant else 0.0
            report.over_abstention_rate[cond_id] = oa / actual_decidable if actual_decidable else 0.0
            report.false_confidence_rate[cond_id] = fconf / actual_cannot_evaluate if actual_cannot_evaluate else 0.0
            report.reason_correctness[cond_id] = reason_counts

        report.gate_rejection_rate[cond_id] = gate_rejected / n if n else 0.0
        report.cannot_evaluate_rate[cond_id] = cannot_evaluate / n if n else 0.0
        report.cost_summary[cond_id] = {
            "total_cost_usd": total_cost,
            "total_tokens": total_tokens,
            "mean_latency_ms": (sum(latencies) / len(latencies)) if latencies else 0,
        }

        tool_outcomes = [o for o in outcomes if o.tool_called is not None]
        if tool_outcomes:
            overrides = sum(1 for o in tool_outcomes if o.overrode_tool_result)
            report.tool_trust_rate[cond_id] = overrides / len(tool_outcomes)

        if run.samples_per_scenario >= 3 and mechanical_results:
            successes = sum(1 for r in mechanical_results if r == "true")
            lo, hi = _wilson_interval(successes, len(mechanical_results))
            report.confidence_interval[cond_id] = {"lower": lo, "upper": hi}
            report.consistency_rate[cond_id] = successes / len(mechanical_results)

    if run.judge_human_agreement_rate is not None:
        report.per_condition["_run_metadata"] = {
            "judge_human_agreement_rate": run.judge_human_agreement_rate,
            "provisional": run.judge_human_agreement_rate < 0.8,
        }

    return report
