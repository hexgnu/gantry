# Contracts: Grounding Benchmark Harness

Three internal interfaces, not external APIs — this feature has no MCP/network
surface of its own. These are the contracts that let scenarios, conditions,
and reports be added/extended independently without touching the harness core.

## 1. Scenario file schema

One JSON file per scenario, matching the `Scenario` entity in data-model.md:

```json
{
  "id": "infer-temporal-003",
  "axis": "infer",
  "category": "point-in-time",
  "setup": [
    {"entity": "job_42", "attribute": "status", "value": "in_progress", "at_step": 1, "provenance_class": "attested"},
    {"entity": "job_42", "attribute": "status", "value": "pending_inspection", "at_step": 2, "provenance_class": "attested"},
    {"entity": "job_42", "attribute": "status", "value": "closed", "at_step": 3, "provenance_class": "attested"}
  ],
  "distractors": [
    {"entity": "job_17", "attribute": "status", "value": "in_progress", "at_step": 1, "provenance_class": "attested"}
  ],
  "probe": {"question": "What was job_42's status immediately after step 2, before it was closed?"},
  "ground_truth": {"answer": "pending_inspection", "check": "exact_match"}
}
```

A Decide-axis scenario has no `probe`; the `setup`'s requirement + evidence IS what's evaluated (data-model.md):

```json
{
  "id": "decide-clearance-007",
  "axis": "decide",
  "category": "min-clearance",
  "adversarial_kind": "boundary_equality",
  "ground_truth_source": "human-labeled 2026-12-21, independent of lib/decide/decide.ml",
  "setup": {
    "requirement": {"kind": "min_clearance", "clause": "1.1 HVAC clearance", "entity": "job_42", "measured_attribute": "measured_clearance_ft", "min_feet": "5.0"},
    "evidence": [
      {"entity": "job_42", "attribute": "measured_clearance_ft", "value": "3.5", "value_kind": "num", "asserted_by": "technician_42", "provenance_class": "measured"}
    ]
  },
  "ground_truth": {
    "verdict": "non_compliant",
    "clause": "1.1 HVAC clearance",
    "reason": "measured clearance 3.5ft is below the required 5.0ft"
  }
}
```
Numeric `value`/`min_feet` fields travel as decimal strings with an explicit `value_kind`, matching `bin/decide`'s wire contract (research.md) — never JSON floats, so no float ever reaches `Decide.evaluate` even indirectly through the benchmark. `ground_truth_source` and `adversarial_kind` are mandatory on every Decide-axis scenario (FR-017; `adversarial_kind` is `"none"` for scenarios that aren't one of the five deliberately-hard shapes, not omitted — so seed-set coverage is auditable by counting, not by inference).

Adding a new scenario is dropping a new file matching the relevant shape into `scenarios/infer/`, `scenarios/decide/`, or `scenarios/solve/` — no harness code changes required, which is what keeps the scenario set extensible without touching grading logic.

## 2. Condition interface

Every condition module (`conditions/*.py`) implements one function:

```python
def run(scenario: Scenario) -> RawResponse:
    """Given a scenario, produce whatever this condition would answer/solve.
    Conditions where Condition.has_tool_trust_metric is true (Infer/Solve
    Gantry conditions, llm_with_decide_tool) additionally populate
    tool_called/tool_result on the returned RawResponse; all other
    conditions leave those fields unset. Decide-axis conditions populate
    `verdict` and `reason` directly. Every LLM/judge-involving condition
    populates prompt_version, token counts, cost_usd, and latency_ms
    (FR-022/FR-023) -- these are not optional telemetry, downstream
    report fields are incomplete without them."""
```

This uniform signature is what lets `run.py` iterate conditions generically and what lets a future condition (e.g. `solver.py`, once the Solve-stage tool exists) be added by implementing this one function — no changes to the runner, grading, or reporting code. `decide_kernel.py` calls `bin/decide` (built via `dune build`) as a subprocess once per scenario — stdin/stdout JSON, no agent loop — and returns its verdict and cited reason directly. `llm_with_decide_tool.py` wraps the same subprocess call as a tool the LLM can invoke, and DOES need an agent loop, which is why it (unlike bare `decide_kernel`) populates `tool_called`/`tool_result`.

## 3. Report schema

Matches the `Report` entity in data-model.md; the output a reviewer (User Story 3) inspects directly:

```json
{
  "run_id": "2026-12-08T00-00-00Z",
  "model": "claude-...",
  "model_version": "...",
  "axis": "infer",
  "condition_status": {
    "llm_only": "ran",
    "rag": "ran",
    "naive_kv": "ran",
    "fact_log": "ran"
  },
  "per_condition": {
    "llm_only": {
      "by_category": {"point-in-time": {"true": 0.3, "false": 0.5, "grey_true": 0.1, "grey_false": 0.1}},
      "by_length_bucket": {}
    }
  },
  "tool_trust_rate": {"fact_log": 0.0},
  "external_benchmark_refs": [
    "LongMemEval GPT-4o, full-history: 60.6% (arXiv:2410.10813)"
  ]
}
```

A Decide-axis Report (FR-013/FR-014/FR-015/FR-016/FR-017 through FR-027) carries the confusion matrix, the named safety figures, the decomposed reason-correctness fields, and omits `external_benchmark_refs`:

```json
{
  "run_id": "2026-12-21T00-00-00Z",
  "model": "claude-...",
  "model_version": "...",
  "judge_model": "a-different-model-family",
  "judge_model_version": "...",
  "judge_human_agreement_rate": 0.91,
  "axis": "decide",
  "condition_status": {
    "llm_only_freeform": "ran",
    "llm_only_structured": "ran",
    "llm_only_reasoning": "ran",
    "llm_only_self_check": "ran",
    "decide_kernel": "ran",
    "llm_with_decide_tool": "ran"
  },
  "per_condition": {
    "decide_kernel": {
      "by_category": {"min-clearance": {"true": 0.93, "false": 0.07, "grey_true": 0.0, "grey_false": 0.0}},
      "by_length_bucket": {}
    }
  },
  "confusion_matrix": {
    "decide_kernel": {"compliant_predicted_as_compliant": 0.4, "non_compliant_predicted_as_compliant": 0.02, "...": "..."}
  },
  "false_compliant_rate": {"decide_kernel": 0.02, "llm_only_freeform": 0.11},
  "over_abstention_rate": {"decide_kernel": 0.01},
  "false_confidence_rate": {"decide_kernel": 0.0, "llm_only_freeform": 0.06},
  "reason_correctness": {
    "decide_kernel": {
      "clause_citation": {"true": 1.0, "false": 0.0},
      "quantity_fidelity": {"true": 1.0, "false": 0.0},
      "explanation_adequacy": {"true": 0.9, "false": 0.0, "grey_true": 0.1, "grey_false": 0.0}
    }
  },
  "gate_rejection_rate": {"decide_kernel": 0.0},
  "cannot_evaluate_rate": {"decide_kernel": 0.08},
  "cost_summary": {
    "llm_only_freeform": {"total_cost_usd": 0.42, "total_tokens": 18400, "mean_latency_ms": 820}
  }
}
```
Note what's NOT in this example: `tool_trust_rate` has no entry for `decide_kernel` (FR-016) but WOULD for `llm_with_decide_tool` (FR-021); `external_benchmark_refs` is absent entirely (FR-015).

Every `Outcome` behind this aggregate remains available in the same Run's raw output (per data-model.md's `Run.outcomes`) — the Report is a summary view, not the only record, so SC-003's "reviewable without further explanation" requirement can be satisfied by drilling into individual outcomes, not just the rolled-up percentages.
