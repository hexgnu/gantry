# Quickstart: Validating the Grounding Benchmark

Proves the three user stories in [spec.md](./spec.md) once the harness exists. A validation script, not an implementation guide — see [data-model.md](./data-model.md) and [contracts/harness-contracts.md](./contracts/harness-contracts.md) for the shapes referenced below.

## Prerequisites

- `benchmarks/grounding/` Python project installed (`pip install -e .` or equivalent).
- A small seed scenario set (2-3 scenarios covering `current-state`, `point-in-time`, and `provenance` categories) in `scenarios/infer/`.
- `001-fact-grounding-log`'s `gantry-mcp` binary built and runnable, for the `gantry_factlog` condition.
- Network access and credentials for the LLM provider used across all conditions.

## Scenario A — get a defensible Infer-axis result (User Story 1, P1)

1. Run `python run.py --axis infer`.
2. **Expect**: a `Report` is produced covering all four conditions (`llm_only`, `rag`, `naive_kv`, `gantry_factlog`), with `condition_status` showing `"ran"` for all four.
3. Inspect `per_condition.gantry_factlog.by_category["point-in-time"]` vs. `per_condition.llm_only.by_category["point-in-time"]`. **Expect**: a visible accuracy gap, consistent with the pattern already documented in prior research (LongMemEval-style point-in-time/knowledge-update questions are where LLM-only degrades hardest).
4. Inspect `tool_trust_rate.gantry_factlog`. **Expect**: a numeric value present and reported separately from `per_condition.gantry_factlog`'s accuracy figures — not merged into them.

## Scenario B — make the result trustworthy to an outsider (User Story 2, P2)

1. Hand only `report.json` and `spec.md`/`research.md` (not verbal explanation) to someone unfamiliar with the project.
2. **Expect**: they can correctly state which condition performed best/worst on `point-in-time` and `provenance` categories using only the Report.
3. Pick one `grey_true` or `grey_false` outcome from the raw `Run.outcomes`. **Expect**: its `grading_method` field is `"judged"`, distinguishing it from the mechanically-graded majority — confirming FR-010's "traceable, not just a summary score" requirement.

## Scenario C — Solve axis is specified but correctly blocked (User Story 3, P3)

1. Run `python run.py --axis solve` (before any Solve-stage tool exists).
2. **Expect**: the command does not fail silently or produce a fabricated Report. `condition_status` for `llm_writes_solver` and `gantry_solver` reports `"blocked: Solve-stage tool not yet available"` (or equivalent), per FR-012.
3. **Expect**: no `Outcome` rows exist for the blocked conditions — confirming the data-model.md invariant that a blocked condition contributes zero outcomes rather than placeholders.

## Scenario D — determinism (SC-005)

1. Run `python run.py --axis infer` twice against the same scenario set and same pinned model version.
2. **Expect**: every Outcome with `grading_method: "mechanical"` has an identical `classification` across both runs. (Outcomes with `grading_method: "judged"` are not required to be bit-identical — only the mechanical majority is held to this bar, per FR-009.)

## Pass/fail

Scenarios A and D together are the bar for calling this feature done — a result exists, and its mechanically-gradable portion is reproducible. Scenario B (outsider trust) and Scenario C (blocked-axis correctness) are real acceptance criteria, not optional — but their outcome is qualitative judgment and status-field correctness, not a number to hit.
