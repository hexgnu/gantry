"""Aggregate a Run's Outcomes into a Report (data-model.md)."""

from __future__ import annotations

import math
from collections import Counter, defaultdict
from pathlib import Path

from grading.judged import AGREEMENT_FLOOR
from models import AttributionResult, CaseReport, Outcome, Report, Run, Scenario, StageOutcome
from ollama_client import prompt_version

PROMPTS_DIR = Path(__file__).resolve().parent / "prompts"


def prompt_registry() -> dict[str, str]:
    """hash -> prompt file, so every Outcome.prompt_version in a persisted
    run can be traced back to the exact prompt text that produced it."""
    return {prompt_version(path.read_text()): f"prompts/{path.name}" for path in sorted(PROMPTS_DIR.glob("*.txt"))}


def _wilson_interval(successes: int, n: int, z: float = 1.96) -> tuple[float, float]:
    if n == 0:
        return (0.0, 0.0)
    p = successes / n
    denom = 1 + z**2 / n
    centre = p + z**2 / (2 * n)
    margin = z * math.sqrt((p * (1 - p) + z**2 / (4 * n)) / n)
    return ((centre - margin) / denom, (centre + margin) / denom)


def _rate(numerator: int, denominator: int) -> float | None:
    """None, never 0.0, when the denominator is empty: "this failure mode had
    no case where it could occur" and "it never occurred" are different
    findings, and 0.0 claims the second. Rounded to 4 places: these are
    rates over at most dozens of cases; 15 digits of float noise implies
    precision the data doesn't have."""
    if denominator == 0:
        return None
    return round(numerator / denominator, 4)


def _zero_counts() -> dict:
    # A fresh dict every call, NOT a closure over a mutating outer
    # variable. A prior version used defaultdict(lambda: dict(counts))
    # where `counts` was also being mutated in the same loop body; the
    # factory captured whatever `counts` held *at first access*, which
    # already included the current iteration's increment, so the first
    # scenario in every category/adversarial_kind bucket was counted
    # twice. Caught by re-running a known-size (2-scenario) smoke test
    # and finding the totals didn't add up.
    return {"true": 0, "false": 0, "grey_true": 0, "grey_false": 0}


def build_report(run: Run, scenarios_by_id: dict[str, Scenario]) -> Report:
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
        not_judged = 0
        judge_unparseable = 0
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
            if o.reason_judge_status == "not_judged":
                not_judged += 1
            elif o.reason_judge_status == "judge_unparseable":
                judge_unparseable += 1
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

        # The headline figure, with a Wilson 95% CI at ANY n: a binomial CI
        # over 16 scenarios is wide but valid; what n means is labeled so
        # nobody reads it as 16 independent samples of one scenario.
        verdict_correct = counts["true"]
        ci_lo, ci_hi = _wilson_interval(verdict_correct, n)
        report.verdict_correctness[cond_id] = {
            "rate": _rate(verdict_correct, n),
            "correct": verdict_correct,
            "n": n,
            "n_is": "graded scenario outcomes for this condition (scenarios x samples_per_scenario)",
            "wilson_95_ci": {"lower": round(ci_lo, 4), "upper": round(ci_hi, 4)},
        }

        # Outside the any(predicted) gate below: a condition whose every
        # response was unparseable must still report unparseable_rate=1.0,
        # not vanish from the report.
        report.unparseable_rate[cond_id] = _rate(sum(1 for o in outcomes if o.predicted_verdict is None), n)

        if any(o.predicted_verdict for o in outcomes):
            report.confusion_matrix[cond_id] = dict(matrix)
            # Each rate is a fraction of the relevant ACTUAL-class count, not of
            # n (total scenarios for this condition). Dividing by n dilutes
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
            oa = sum(
                1
                for o in outcomes
                if o.actual_verdict != "cannot_evaluate" and o.predicted_verdict == "cannot_evaluate"
            )
            # predicted_verdict None (unparseable) is its own category below,
            # never false confidence: a response the parser couldn't read did
            # not confidently assert a wrong verdict.
            fconf = sum(
                1
                for o in outcomes
                if o.actual_verdict == "cannot_evaluate"
                and o.predicted_verdict is not None
                and o.predicted_verdict != "cannot_evaluate"
            )
            report.false_compliant_rate[cond_id] = _rate(fc, actual_non_compliant)
            report.false_alarm_rate[cond_id] = _rate(fa, actual_compliant)
            report.over_abstention_rate[cond_id] = _rate(oa, actual_decidable)
            report.false_confidence_rate[cond_id] = _rate(fconf, actual_cannot_evaluate)
            for bucket in reason_counts.values():
                bucket["n"] = sum(v for key, v in bucket.items() if key != "n")
            if all(o.reason_judge_status is None for o in outcomes):
                # Judged grading withheld this run (see run.py): an
                # all-zero explanation_adequacy bucket would read as "graded,
                # nothing passed", which is not what happened.
                del reason_counts["explanation_adequacy"]
            else:
                # "No candidate reason, judge never called" and "judge
                # called, no usable majority" are each their own count, never
                # folded into the judged true/false buckets.
                adequacy = reason_counts["explanation_adequacy"]
                adequacy["not_judged"] = not_judged
                adequacy["judge_unparseable"] = judge_unparseable
            report.reason_correctness[cond_id] = reason_counts

        report.gate_rejection_rate[cond_id] = _rate(gate_rejected, n)
        report.cannot_evaluate_rate[cond_id] = _rate(cannot_evaluate, n)
        report.cost_summary[cond_id] = {
            "total_cost_usd": total_cost,
            "total_tokens": total_tokens,
            "mean_latency_ms": (sum(latencies) / len(latencies)) if latencies else 0,
        }

        tool_outcomes = [o for o in outcomes if o.tool_called is not None]
        if tool_outcomes:
            # Only non_compliant/cannot_evaluate tool results are overridable
            # (_overrode never flags a compliant result), so only they belong
            # in the denominator; dividing by every tool call understates
            # the rate by however many compliant results were in the set.
            overridable = [
                o for o in tool_outcomes if (o.tool_result or {}).get("verdict") in ("non_compliant", "cannot_evaluate")
            ]
            overrides = sum(1 for o in overridable if o.overrode_tool_result)
            report.tool_override_rate[cond_id] = _rate(overrides, len(overridable))

        # Cross-sample figures: only meaningful with repeated samples per
        # scenario. The headline Wilson CI above is NOT gated on this.
        if run.samples_per_scenario >= 3 and mechanical_results:
            successes = sum(1 for r in mechanical_results if r == "true")
            lo, hi = _wilson_interval(successes, len(mechanical_results))
            report.confidence_interval[cond_id] = {"lower": round(lo, 4), "upper": round(hi, 4)}
            report.accuracy[cond_id] = _rate(successes, len(mechanical_results))

    report.run_metadata = {
        "model": run.model,
        "model_version": run.model_version,
        "temperature": run.temperature,
        "seed": run.seed,
        "samples_per_scenario": run.samples_per_scenario,
        "prompt_versions": prompt_registry(),
    }
    if run.judge_model is not None or run.judge_human_agreement_rate is not None:
        report.run_metadata["judge"] = {
            "model": run.judge_model,
            "model_version": run.judge_model_version,
            "prompt_version": run.judge_prompt_version,
            "k": run.judge_k,
            "temperature": run.judge_temperature,
            "seeds": run.judge_seeds,
            "human_agreement_rate": run.judge_human_agreement_rate,
            "agreement_floor": AGREEMENT_FLOOR,
            "provisional": run.judge_human_agreement_rate is not None
            and run.judge_human_agreement_rate < AGREEMENT_FLOOR,
        }

    return report


# --- Case axis (specs/005-bench-of-benchmarks) ---

_DECIDED_VERDICTS = ("compliant", "non_compliant")


def requirement_id(req: dict) -> str:
    """Stable key for one (clause, entity) requirement instance within a
    Case: every clause applies per matching equipment instance, so
    clause alone is not unique."""
    return f"{req['clause']}::{req['entity']}"


def requirement_entity_attribute(req: dict) -> tuple[str, str]:
    """The (entity, attribute) a requirement reads, same addressing
    Gate.reads uses on the OCaml side: min_clearance/range_clearance key
    on measured_attribute, required_evidence_present on evidence_kind."""
    if req["kind"] in ("min_clearance", "range_clearance"):
        return req["entity"], req["measured_attribute"]
    if req["kind"] == "required_evidence_present":
        return req["entity"], req["evidence_kind"]
    raise ValueError(f"unknown requirement kind {req['kind']!r}")


def validate_case_consistency(case: dict) -> list[str]:
    """Catches a Case whose own authored expectations contradict each
    other (spec.md's first Edge Case), checked in both directions, plus
    one authoring-safety check on the evidence keys themselves. A
    Case-authoring error, never silently resolved in either stage's
    favor: this list is purely additive on CaseReport.authoring_errors,
    never consulted by the real per-stage comparison below.

    1. expected_decide marks a requirement already-decided
       (compliant/non_compliant: settled, with no business in Plan's
       open-requirement set at all), yet expected_plan nonetheless
       references that same (entity, attribute) as settled/captured.
    2. The inverse: expected_decide marks a requirement cannot_evaluate
       (open), yet expected_plan's settled_by has no entry for that
       same (entity, attribute) at all: Plan is authored as if it had
       nothing to do, when the Case's own Decide expectation says
       otherwise.
    3. An EVIDENCE key that doesn't match any requirement's
       requirement_id: run.py's `case["evidence"].get(rid, [])` falls
       back to empty evidence silently for any unmatched rid, so a
       typo'd evidence key would otherwise drop a real captured
       measurement and fabricate an open requirement with no warning
       at all. Caught here instead, at Case-authoring-check time."""
    errors = []
    settled_keys = {
        (entry[0]["entity"], entry[0]["attribute"]) for entry in case["expected_plan"].get("settled_by", [])
    }
    requirement_ids = set()
    for req in case["requirements"]:
        rid = requirement_id(req)
        requirement_ids.add(rid)
        decided = case["expected_decide"].get(rid)
        if decided is None:
            continue
        key = requirement_entity_attribute(req)
        if decided["verdict"] in _DECIDED_VERDICTS and key in settled_keys:
            errors.append(
                f"{rid}: expected_decide marks this requirement {decided['verdict']!r} (already decided), "
                "but expected_plan treats it as settled/open anyway"
            )
        if decided["verdict"] == "cannot_evaluate" and key not in settled_keys:
            errors.append(
                f"{rid}: expected_decide marks this requirement 'cannot_evaluate' (open), "
                "but expected_plan's settled_by has no entry for it"
            )

    unmatched_evidence_keys = set(case["evidence"]) - requirement_ids
    errors.extend(
        f"evidence key {key!r} does not match any requirement's requirement_id (typo?)"
        for key in sorted(unmatched_evidence_keys)
    )

    return errors


def _normalize_plan(plan: dict) -> tuple:
    """Order-independent comparison: a real plan's captures/settled_by
    list order is an implementation artifact of clingo's answer-set
    enumeration, never semantically meaningful. settled_by is a
    MULTISET (Counter), not a set: two open requirements that settle to
    the identical (key, capture) pair are two real, distinct input
    requirements, and a plan missing one of them is a real mismatch;
    a frozenset would silently collapse the duplicate and hide exactly
    that case (confirmed: reproduced with two open requirements sharing
    one fact, dropping one settled_by entry from the actual plan, and
    finding frozenset-based comparison reported it as matched)."""
    captures = frozenset(tuple(c) for c in plan.get("captures", []))
    settled = Counter((e["entity"], e["attribute"], tuple(cap)) for e, cap in plan.get("settled_by", []))
    return (plan.get("total_captures"), captures, settled)


def build_case_report(case: dict, decide_results: dict[str, dict], plan_result: dict) -> CaseReport:
    """Builds the Case-axis CaseReport: one StageOutcome per boundary
    (always-blocked Extract/Ground, one per Decide requirement, one for
    Plan), each compared only against that stage's OWN expected value
    from the Case (never another stage's actual output, per
    specs/005-bench-of-benchmarks/research.md Decision 5), then the
    first (pipeline-order) divergence named as the attribution, or
    absent entirely when every real stage matched."""
    case_id = case["case_id"]
    authoring_errors = validate_case_consistency(case)

    stage_outcomes = [
        StageOutcome(
            case_id=case_id, stage="extract", blocked=True, blocked_reason="no Extract implementation exists yet"
        ),
        StageOutcome(
            case_id=case_id, stage="ground", blocked=True, blocked_reason="no Ground implementation exists yet"
        ),
    ]

    decide_mismatch: tuple[str, dict, dict] | None = None
    for req in case["requirements"]:
        rid = requirement_id(req)
        expected = case["expected_decide"][rid]
        actual = decide_results[rid]
        matched = expected["verdict"] == actual["verdict"]
        stage_outcomes.append(
            StageOutcome(
                case_id=case_id,
                stage="decide",
                requirement_id=rid,
                expected=expected,
                actual=actual,
                matched=matched,
            )
        )
        if not matched and decide_mismatch is None:
            decide_mismatch = (rid, expected, actual)

    expected_plan = case["expected_plan"]
    plan_matched = _normalize_plan(plan_result) == _normalize_plan(expected_plan)
    stage_outcomes.append(
        StageOutcome(
            case_id=case_id,
            stage="plan",
            expected=expected_plan,
            actual=plan_result,
            matched=plan_matched,
        )
    )

    # Fixed pipeline order, decide before plan: the first real
    # divergence is the attribution, never a later stage's disagreement
    # with an upstream stage's (possibly already-wrong) actual output.
    attribution = None
    if decide_mismatch is not None:
        rid, expected, actual = decide_mismatch
        attribution = AttributionResult(
            case_id=case_id,
            attributed_stage="decide",
            requirement_id=rid,
            expected=expected,
            actual=actual,
        )
    elif not plan_matched:
        attribution = AttributionResult(
            case_id=case_id,
            attributed_stage="plan",
            requirement_id=None,
            expected=expected_plan,
            actual=plan_result,
        )

    return CaseReport(
        case_id=case_id,
        stage_outcomes=stage_outcomes,
        attribution=attribution,
        authoring_errors=authoring_errors,
    )
