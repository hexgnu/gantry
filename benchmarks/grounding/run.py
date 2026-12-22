"""T010/T026: CLI entrypoint. `python run.py --axis decide` is the fully
real path this fork prioritized (zero external blockers, per tasks.md's
own Implementation Strategy). --axis infer/solve report every condition
honestly blocked (FR-012) rather than a placeholder result -- building
out RAG/naive_kv/fact_log's real logic was out of scope for this pass;
see the completion report for what that leaves incomplete.
"""

from __future__ import annotations

import argparse
import dataclasses
import json
import time

from grading.judged import (
    AGREEMENT_FLOOR,
    JUDGE_MODEL,
    JUDGE_PROMPT_VERSION,
    compute_judge_human_agreement,
    judge_explanation_adequacy,
    load_judge_calibration_set,
)
from grading.mechanical import classify_clause_citation, classify_quantity_fidelity, classify_verdict
from models import Outcome, Run
from report import build_report
from scenarios_loader import load_scenarios


def run_decide_axis() -> Run:
    from conditions.decide_kernel import DecideKernel
    from conditions.llm_only_ladder import all_rungs
    from conditions.llm_with_decide_tool import LlmWithDecideTool

    scenarios = load_scenarios("decide")
    scenarios_by_id = {s.id: s for s in scenarios}
    conditions = [*all_rungs(), DecideKernel(), LlmWithDecideTool()]

    run = Run(
        run_id=f"decide-{int(time.time())}",
        axis="decide",
        model="qwen2.5:7b",
        model_version="latest",
        temperature=0.0,
        seed=42,
        samples_per_scenario=1,  # k>=3 deferred -- see completion report
        judge_model=JUDGE_MODEL,
        judge_model_version="latest",
    )

    for cond in conditions:
        run.condition_status[cond.id] = "ran"
        for scenario in scenarios:
            req = scenario.setup["requirement"]
            req_value = req.get("min_feet") or ""
            evidence_value = next(
                (e["value"] for e in scenario.setup["evidence"] if e["attribute"] == req.get("measured_attribute")),
                "",
            )
            resp = cond.run(scenario)
            classification, predicted, actual = classify_verdict(resp.verdict, scenario.ground_truth["verdict"])
            clause_cls = classify_clause_citation(resp.clause, scenario.ground_truth["clause"])
            qty_cls = classify_quantity_fidelity(resp.reason, evidence_value, req_value)
            reason_cls, _votes, judge_pt, judge_ct = judge_explanation_adequacy(scenario, resp.reason)
            run.outcomes.append(
                Outcome(
                    scenario_id=scenario.id,
                    condition_id=cond.id,
                    raw_response=resp.text,
                    classification=classification,
                    grading_method="mechanical",
                    predicted_verdict=predicted,
                    actual_verdict=actual,
                    clause_citation_classification=clause_cls,
                    quantity_fidelity_classification=qty_cls,
                    reason_classification=reason_cls,
                    reason_provisional=False,  # set to the real value below, once the judge calibration rate is known
                    tool_called=resp.tool_called,
                    tool_result=resp.tool_result,
                    overrode_tool_result=resp.overrode_tool_result,
                    prompt_version=resp.prompt_version,
                    # Per data-model.md: prompt_tokens/completion_tokens include
                    # judge-call tokens when this Outcome required judging.
                    prompt_tokens=(resp.prompt_tokens or 0) + judge_pt,
                    completion_tokens=(resp.completion_tokens or 0) + judge_ct,
                    cost_usd=resp.cost_usd,
                    latency_ms=resp.latency_ms,
                    gate_rejected=resp.gate_rejected,
                )
            )

    run.judge_prompt_version = JUDGE_PROMPT_VERSION
    run.judge_human_agreement_rate = compute_judge_human_agreement(load_judge_calibration_set())
    provisional = run.judge_human_agreement_rate < AGREEMENT_FLOOR
    for outcome in run.outcomes:
        if outcome.reason_classification is not None:
            outcome.reason_provisional = provisional
    report = build_report(run, scenarios_by_id)
    return run, report


def run_blocked_axis(axis: str, condition_ids: list[str], reason: str) -> tuple[Run, object]:
    run = Run(run_id=f"{axis}-{int(time.time())}", axis=axis, model="n/a", model_version="n/a")
    for cid in condition_ids:
        run.condition_status[cid] = f"blocked: {reason}"
    from report import Report

    report = Report(run_id=run.run_id, condition_status=run.condition_status)
    return run, report


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--axis", choices=["infer", "decide", "solve"], required=True)
    args = parser.parse_args()

    if args.axis == "decide":
        run, report = run_decide_axis()
    elif args.axis == "infer":
        run, report = run_blocked_axis(
            "infer",
            ["llm_only", "llm_only_full_history", "rag", "naive_kv", "fact_log"],
            "gantry-mcp (001-fact-grounding-log) not yet available; Infer-axis conditions not implemented this pass",
        )
    else:
        run, report = run_blocked_axis(
            "solve",
            ["llm_writes_solver", "solver"],
            "Solve-stage tool (reasoning_backend) not wired into Core.invoke_backend",
        )

    out_path = f"report-{run.axis}.json"
    # Both Run (raw_response/prompt_version/tokens per Outcome, model/temperature/
    # seed/judge provenance) and Report (the aggregated figures) are persisted --
    # a prior version wrote only the Report, which discarded every raw LLM
    # response and the Run-level provenance the moment the process exited.
    with open(out_path, "w") as f:
        json.dump({"run": dataclasses.asdict(run), "report": dataclasses.asdict(report)}, f, indent=2, default=str)
    print(f"Wrote {out_path}")
    print(json.dumps(dataclasses.asdict(report), indent=2, default=str))


if __name__ == "__main__":
    main()
