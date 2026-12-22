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
from models import Outcome, Report, Run
from ollama_client import JUDGE_MODEL, JUDGE_TEMPERATURE, MODEL_SEED, MODEL_TEMPERATURE, MODEL_UNDER_TEST
from report import build_report
from scenarios_loader import load_scenarios


def quantity_grading_inputs(scenario) -> tuple[list[str], str | None]:  # noqa: ANN001
    """(all evidence values for the requirement's attribute, numeric threshold
    or None). Branches on requirement kind: required_evidence_present has no
    numeric threshold, so its requirement value is None (not applicable) --
    a prior version passed `req.get("min_feet") or ""`, which graded all 8
    required_evidence_present scenarios against the empty string, would
    swallow a legitimate threshold of "0", and took only the FIRST evidence
    value via next(...), so citing the second of two conflicting duplicate
    readings was graded a fabrication (HIGH #32)."""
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
    a content-keyed response cache unnecessary -- the rerun cost it would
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
    # withholds judged grading for the whole run (SC-012) -- figures from a
    # judge that disagrees with a human on known cases are noise, not data.
    calibration = load_judge_calibration_set()
    agreement = compute_judge_human_agreement(calibration)
    judging_enabled = agreement >= AGREEMENT_FLOOR
    print(f"judge-human agreement {agreement:.4f} (floor {AGREEMENT_FLOOR}) -> "
          f"judged grading {'enabled' if judging_enabled else 'WITHHELD'}")

    run = Run(
        run_id=f"decide-{int(time.time())}",
        axis="decide",
        model=MODEL_UNDER_TEST,
        model_version="latest",
        temperature=MODEL_TEMPERATURE,
        seed=MODEL_SEED,
        samples_per_scenario=1,  # k>=3 deferred -- see completion report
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


def run_blocked_axis(axis: str, condition_ids: list[str], reason: str) -> tuple[Run, Report]:
    run = Run(run_id=f"{axis}-{int(time.time())}", axis=axis, model="n/a", model_version="n/a")
    for cid in condition_ids:
        run.condition_status[cid] = f"blocked: {reason}"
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
    # Report written: the crash-recovery checkpoint has served its purpose.
    checkpoint_path(run.axis).unlink(missing_ok=True)
    print(f"Wrote {out_path}")
    print(json.dumps(dataclasses.asdict(report), indent=2, default=str))


if __name__ == "__main__":
    main()
