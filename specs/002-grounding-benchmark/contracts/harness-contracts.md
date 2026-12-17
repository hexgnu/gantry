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
    {"entity": "claim_42", "attribute": "amount", "value": 62000, "at_step": 1, "provenance_class": "attested"},
    {"entity": "claim_42", "attribute": "status", "value": "pending", "at_step": 2, "provenance_class": "attested"},
    {"entity": "claim_42", "attribute": "status", "value": "approved", "at_step": 3, "provenance_class": "attested"}
  ],
  "distractors": [
    {"entity": "claim_17", "attribute": "amount", "value": 9000, "at_step": 1, "provenance_class": "attested"}
  ],
  "probe": {"question": "What was claim_42's status immediately after step 2, before it was approved?"},
  "ground_truth": {"answer": "pending", "check": "exact_match"}
}
```

Adding a new scenario is dropping a new file matching this shape into `scenarios/infer/` or `scenarios/solve/` — no harness code changes required, which is what keeps the scenario set extensible without touching grading logic.

## 2. Condition interface

Every condition module (`conditions/*.py`) implements one function:

```python
def run(scenario: Scenario) -> RawResponse:
    """Given a scenario, produce whatever this condition would answer/solve.
    Gantry conditions additionally populate tool_called/tool_result on the
    returned RawResponse; non-Gantry conditions leave those fields unset."""
```

This uniform signature is what lets `run.py` iterate conditions generically and what lets a future condition (e.g. `gantry_solver.py`, once the Solve-stage tool exists) be added by implementing this one function — no changes to the runner, grading, or reporting code.

## 3. Report schema

Matches the `Report` entity in data-model.md; the output a reviewer (User Story 2) inspects directly:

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
    "gantry_factlog": "ran"
  },
  "per_condition": {
    "llm_only": {
      "by_category": {"point-in-time": {"true": 0.3, "false": 0.5, "grey_true": 0.1, "grey_false": 0.1}},
      "by_length_bucket": {}
    }
  },
  "tool_trust_rate": {"gantry_factlog": 0.0},
  "external_benchmark_refs": [
    "LongMemEval GPT-4o, full-history: 60.6% (arXiv:2410.10813)"
  ]
}
```

Every `Outcome` behind this aggregate remains available in the same Run's raw output (per data-model.md's `Run.outcomes`) — the Report is a summary view, not the only record, so SC-003's "reviewable without further explanation" requirement can be satisfied by drilling into individual outcomes, not just the rolled-up percentages.
