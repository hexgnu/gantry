"""CLI entrypoint. `python run.py --axis decide`/`--axis case` are the
fully real paths. --axis infer/solve are not implemented: they exit
nonzero naming the README's "What's incomplete" caveat, rather than
writing a report whose every figure is null.
"""

from __future__ import annotations

import argparse
import dataclasses
import json
import sys
import time
from pathlib import Path

from grading.judged import (
    AGREEMENT_FLOOR,
    DEFAULT_K,
    JUDGE_PROMPT_VERSION,
    compute_judge_human_agreement,
    judge_explanation_adequacy,
    judge_seeds,
    load_judge_calibration_set,
)
from grading.mechanical import classify_clause_citation, classify_quantity_fidelity, classify_verdict
from models import CaseReport, Outcome, Report, Run, Scenario
from ollama_client import JUDGE_MODEL, JUDGE_TEMPERATURE, MODEL_SEED, MODEL_TEMPERATURE, MODEL_UNDER_TEST
from report import build_case_report, build_report, requirement_entity_attribute, requirement_id
from scenarios_loader import load_scenarios


def quantity_grading_inputs(scenario: Scenario) -> tuple[list[str], str | None]:
    """(all evidence values for the requirement's attribute, numeric threshold
    or None). Branches on requirement kind: required_evidence_present has no
    numeric threshold, so its requirement value is None (not applicable),
    never a sentinel "" to compare against, which would also swallow a
    legitimate threshold of "0". ALL evidence values for the attribute are
    returned, not just the first: a duplicate-evidence scenario has two
    conflicting readings and a reason citing either one is grounded."""
    req = scenario.setup["requirement"]
    if req["kind"] == "min_clearance":
        attribute = req["measured_attribute"]
        threshold = req["min_feet"]
    elif req["kind"] == "required_evidence_present":
        attribute = req["evidence_kind"]
        threshold = None
    else:
        raise ValueError(f"{scenario.id}: unknown requirement kind {req['kind']!r}")
    values = [e["value"] for e in scenario.setup["evidence"] if e["attribute"] == attribute]
    return values, threshold


def checkpoint_path(axis: str) -> Path:
    return Path(f"checkpoint-{axis}.jsonl")


def load_checkpoint(path: Path) -> dict[tuple[str, str], Outcome]:
    """Each completed (condition, scenario) outcome is appended as one JSON
    line the moment it's produced, so a crash mid-run (Ollama restart, OOM,
    ^C) loses at most the in-flight call and a rerun resumes past what's
    done. main() deletes the file once the report is written: the checkpoint
    exists to survive crashes, not to cache completed runs. This also makes
    a content-keyed response cache unnecessary; the rerun cost it would
    save is exactly the cost the checkpoint already avoids."""
    if not path.exists():
        return {}
    completed: dict[tuple[str, str], Outcome] = {}
    for line in path.read_text().splitlines():
        if not line.strip():
            continue
        outcome = Outcome(**json.loads(line))
        completed[(outcome.condition_id, outcome.scenario_id)] = outcome
    return completed


def append_checkpoint(path: Path, outcome: Outcome) -> None:
    with path.open("a") as f:
        f.write(json.dumps(dataclasses.asdict(outcome), default=str) + "\n")


def run_decide_axis() -> tuple[Run, Report]:
    from conditions.decide_kernel import DecideKernel
    from conditions.llm_only_ladder import all_rungs
    from conditions.llm_with_decide_tool import LlmWithDecideTool

    scenarios = load_scenarios("decide")
    scenarios_by_id = {s.id: s for s in scenarios}
    conditions = [*all_rungs(), DecideKernel(), LlmWithDecideTool()]

    # Judge calibration runs FIRST, every run: agreement below the floor
    # withholds judged grading for the whole run, because figures from a
    # judge that disagrees with a human on known cases are noise, not data.
    calibration = load_judge_calibration_set()
    agreement = compute_judge_human_agreement(calibration)
    judging_enabled = agreement >= AGREEMENT_FLOOR
    print(
        f"judge-human agreement {agreement:.4f} (floor {AGREEMENT_FLOOR}) -> "
        f"judged grading {'enabled' if judging_enabled else 'WITHHELD'}"
    )

    run = Run(
        run_id=f"decide-{int(time.time())}",
        axis="decide",
        model=MODEL_UNDER_TEST,
        model_version="latest",
        temperature=MODEL_TEMPERATURE,
        seed=MODEL_SEED,
        # k>=3 is supported (report.py's cross-sample figures activate at 3)
        # but a 16x6 run at k=3 on local 7B models takes 20-30+ minutes;
        # README's "What's incomplete" carries this caveat.
        samples_per_scenario=1,
        judge_human_agreement_rate=agreement,
    )
    if judging_enabled:
        run.judge_model = JUDGE_MODEL
        run.judge_model_version = "latest"
        run.judge_prompt_version = JUDGE_PROMPT_VERSION
        run.judge_k = DEFAULT_K
        run.judge_temperature = JUDGE_TEMPERATURE
        run.judge_seeds = judge_seeds(DEFAULT_K)

    ckpt = checkpoint_path(run.axis)
    completed = load_checkpoint(ckpt)
    if completed:
        print(f"resuming: {len(completed)} (condition, scenario) outcomes already in {ckpt}")

    for cond in conditions:
        run.condition_status[cond.id] = "ran"
        for scenario in scenarios:
            already = completed.get((cond.id, scenario.id))
            if already is not None:
                run.outcomes.append(already)
                continue
            evidence_values, requirement_value = quantity_grading_inputs(scenario)
            resp = cond.run(scenario)
            classification, predicted, actual = classify_verdict(resp.verdict, scenario.ground_truth["verdict"])
            clause_cls = classify_clause_citation(resp.clause, scenario.ground_truth["clause"])
            qty_cls = classify_quantity_fidelity(resp.reason, evidence_values, requirement_value)
            judge = judge_explanation_adequacy(scenario, resp.reason) if judging_enabled else None
            prompt_tokens = resp.prompt_tokens
            completion_tokens = resp.completion_tokens
            if judge is not None and judge.status != "not_judged":
                # data-model.md: judge-call tokens fold into the Outcome that
                # required judging, not a separate easy-to-miss figure.
                prompt_tokens = (prompt_tokens or 0) + judge.prompt_tokens
                completion_tokens = (completion_tokens or 0) + judge.completion_tokens
            outcome = Outcome(
                scenario_id=scenario.id,
                condition_id=cond.id,
                raw_response=resp.text,
                classification=classification,
                grading_method="mechanical",
                predicted_verdict=predicted,
                actual_verdict=actual,
                clause_citation_classification=clause_cls,
                quantity_fidelity_classification=qty_cls,
                reason_classification=judge.classification if judge else None,
                reason_provisional=False,  # judged grading only runs at/above the floor
                reason_judge_status=judge.status if judge else None,
                tool_called=resp.tool_called,
                tool_result=resp.tool_result,
                overrode_tool_result=resp.overrode_tool_result,
                prompt_version=resp.prompt_version,
                prompt_tokens=prompt_tokens,
                completion_tokens=completion_tokens,
                cost_usd=resp.cost_usd,
                latency_ms=resp.latency_ms,
                gate_rejected=resp.gate_rejected,
            )
            run.outcomes.append(outcome)
            append_checkpoint(ckpt, outcome)

    report = build_report(run, scenarios_by_id)
    return run, report


def run_case(case: dict) -> CaseReport:
    """Chains the two real stages for one Case (specs/005-bench-of-
    benchmarks): every requirement through the real bin/decide, the
    cannot_evaluate-for-missing-evidence subset becomes Plan's open-
    requirement set, the real bin/decide-solve computes the
    capture plan, build_case_report compares every stage against the
    Case's own independently-authored expectations. No checkpoint: a
    Case run is a few local kernel subprocess calls, not a multi-minute
    LLM ladder, so crash-resume infrastructure has no real job here.
    Takes a Case dict directly (not just the real hvac_cits_115 one) so
    US2's small constructed-divergence fixtures run through the exact
    same real kernel calls, never a parallel/mocked path."""
    from conditions.decide_kernel import call_decide
    from conditions.decide_solve_cli import call_decide_solve

    decide_results: dict[str, dict] = {}
    open_requirements: list[dict] = []

    for req in case["requirements"]:
        rid = requirement_id(req)
        payload = {
            "rule_set_version": case["rule_set_version"],
            # Threaded explicitly, matching how it's already threaded
            # into the Plan stage's valid_window.asof below: omitting
            # it (as an earlier revision did) makes bin/decide default
            # to wall-clock now per call, so each of a Case's ~N Decide
            # calls would get its own, slightly different timestamp:
            # harmless only by accident for evidence whose asof is
            # safely in the deep past with no valid_until, and a
            # nondeterminism time-bomb for any future Case/fixture that
            # isn't shaped that way.
            "evaluated_at": case["evaluated_at"],
            "requirement": req,
            "evidence": case["evidence"].get(rid, []),
        }
        out, _latency_ms = call_decide(payload)
        if "error" in out:
            raise RuntimeError(f"bin/decide rejected {rid}: {out}")
        decide_results[rid] = out
        if out["verdict"] == "cannot_evaluate":
            entity, attribute = requirement_entity_attribute(req)
            open_requirements.append(
                {
                    "requirement": req,
                    "entity": entity,
                    "attribute": attribute,
                    "valid_window": {"asof": case["evaluated_at"], "valid_until": None},
                }
            )

    plan_result, _plan_latency_ms = call_decide_solve(open_requirements, timeout_s=10)
    if "error" in plan_result:
        raise RuntimeError(f"bin/decide-solve rejected case {case['case_id']}: {plan_result}")

    return build_case_report(case, decide_results, plan_result)


def run_case_axis() -> CaseReport:
    from cases.hvac_cits_115 import CASE

    return run_case(CASE)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--axis", choices=["infer", "decide", "solve", "case"], required=True)
    args = parser.parse_args()

    if args.axis == "case":
        # No Run wrapper: a Case run is deterministic-kernel-only (no
        # LLM, no model/seed/judge provenance to carry), so report-case.json
        # persists just the CaseReport, not a Run+Report pair.
        case_report = run_case_axis()
        out_path = Path("report-case.json")
        with out_path.open("w") as f:
            json.dump({"case_report": dataclasses.asdict(case_report)}, f, indent=2, default=str)
        print(f"Wrote {out_path}")
        print(json.dumps(dataclasses.asdict(case_report), indent=2, default=str))
        return

    if args.axis != "decide":
        # No report at all, rather than one whose every figure is null:
        # an all-null report-infer.json sitting next to a real
        # report-decide.json reads as a measured zero.
        sys.exit(
            f"--axis {args.axis} is not implemented (see benchmarks/grounding/README.md, "
            '"What\'s incomplete"); only --axis decide/case produce a report'
        )
    run, report = run_decide_axis()

    out_path = Path(f"report-{run.axis}.json")
    # Both Run (raw_response/prompt_version/tokens per Outcome, model/temperature/
    # seed/judge provenance) and Report (the aggregated figures) are persisted:
    # writing only the Report would discard every raw LLM response and the
    # Run-level provenance the moment the process exited.
    with out_path.open("w") as f:
        json.dump({"run": dataclasses.asdict(run), "report": dataclasses.asdict(report)}, f, indent=2, default=str)
    # Report written: the crash-recovery checkpoint has served its purpose.
    checkpoint_path(run.axis).unlink(missing_ok=True)
    print(f"Wrote {out_path}")
    print(json.dumps(dataclasses.asdict(report), indent=2, default=str))


if __name__ == "__main__":
    main()
