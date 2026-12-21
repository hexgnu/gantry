# Quickstart: Validating the Grounding Benchmark

Proves the four user stories in [spec.md](./spec.md) once the harness exists. A validation script, not an implementation guide — see [data-model.md](./data-model.md) and [contracts/harness-contracts.md](./contracts/harness-contracts.md) for the shapes referenced below.

## Prerequisites

- `benchmarks/grounding/` Python project installed (`pip install -e .` or equivalent).
- A seed scenario set in `scenarios/infer/` (2-3 scenarios covering `current-state`, `point-in-time`, and `provenance`) and a seed set in `scenarios/decide/` covering `min-clearance`/`required-evidence-present`, each including the FR-017 adversarial cases (unit variants, boundary equality, polarity, wrong-entity evidence), with ground truth authored independently of `lib/decide/decide.ml`.
- `001-fact-grounding-log`'s `gantry-mcp` binary built and runnable, for the `gantry_factlog` condition. (Not needed for the Decide axis — `gantry_decide`/`llm_with_gantry_decide` call the real `bin/decide_cli` binary, built via `dune build`, as a subprocess.)
- A judge model from a different family than any model under test (FR-019).
- Network access and credentials for the LLM provider(s) used across all conditions.

## Scenario A — get a defensible Infer-axis result (User Story 1, P1)

1. Run `python run.py --axis infer`.
2. **Expect**: a `Report` is produced covering all four conditions (`llm_only`, `rag`, `naive_kv`, `gantry_factlog`), with `condition_status` showing `"ran"` for all four.
3. Inspect `per_condition.gantry_factlog.by_category["point-in-time"]` vs. `per_condition.llm_only.by_category["point-in-time"]`. **Expect**: a visible accuracy gap, consistent with the pattern already documented in prior research (LongMemEval-style point-in-time/knowledge-update questions are where LLM-only degrades hardest).
4. Inspect `tool_trust_rate.gantry_factlog`. **Expect**: a numeric value present and reported separately from `per_condition.gantry_factlog`'s accuracy figures — not merged into them.

## Scenario A2 — get a defensible Decide-axis result (User Story 2, P1)

1. Run `python run.py --axis decide`. No prerequisite dependency needs to exist first, but `bin/decide_cli` must be built (`dune build`) — `gantry_decide`/`llm_with_gantry_decide` call it as a real subprocess per scenario, never a hardcoded demo.
2. **Expect**: a `Report` is produced covering the full roster — the four-rung `llm_only_decide` ladder (FR-018), bare `gantry_decide`, and `llm_with_gantry_decide` (FR-021) — with `condition_status` showing `"ran"` for all of them.
3. **Expect, and this is the correction from this spec's prior revision**: `gantry_decide` does NOT score at or near 100%, or if it does, that is flagged as a scenario-design defect per SC-008, not reported as a result — the seed set's FR-017 adversarial cases (unit variants, boundary equality, polarity, wrong-entity evidence) exist specifically to make a suspiciously-clean score impossible to produce honestly.
4. Inspect the 3×3 confusion matrix (FR-020) for each condition. **Expect**: the false-`Compliant` rate is reported as its own figure (SC-009), distinct from overall verdict-correctness, for every condition including `gantry_decide`.
5. Inspect `reason_correctness` (clause-citation, quantity-fidelity, explanation-adequacy — FR-020) vs. verdict-correctness. **Expect**: all four figures present and distinct per FR-014/FR-020 — never merged.
6. Inspect `tool_trust_rate.llm_with_gantry_decide`. **Expect**: present, since this condition — not bare `gantry_decide` — represents specs/003's actual shipped shape (FR-021). **Expect**: no `tool_trust_rate` entry for bare `gantry_decide` (FR-016) and no `external_benchmark_refs` entries for this axis (FR-015) — both correctly absent, not reported as zero/empty-but-expected.
7. Inspect `prompt_version`, token/cost figures (FR-022/FR-023), and gate-rejection/`Cannot_evaluate` rates (FR-027) on every LLM-involving Outcome. **Expect**: all present and non-null per SC-010.

## Scenario B — make the result trustworthy to an outsider (User Story 3, P2)

1. Hand only `report.json` and `spec.md`/`research.md` (not verbal explanation) to someone unfamiliar with the project.
2. **Expect**: they can correctly state which condition performed best/worst on `point-in-time` and `provenance` categories using only the Infer-axis Report, and separately, rank the full Decide-axis roster (the `llm_only_decide` ladder, `gantry_decide`, `llm_with_gantry_decide`) on both verdict-correctness and false-`Compliant` rate using only the Decide-axis Report.
3. Pick one `grey_true` or `grey_false` outcome from the raw `Run.outcomes`. **Expect**: its `grading_method` field is `"judged"`, distinguishing it from the mechanically-graded majority — confirming FR-010's "traceable, not just a summary score" requirement.

## Scenario C — Solve axis is specified but correctly blocked (User Story 4, P3)

1. Run `python run.py --axis solve` (before any Solve-stage tool exists).
2. **Expect**: the command does not fail silently or produce a fabricated Report. `condition_status` for `llm_writes_solver` and `gantry_solver` reports `"blocked: Solve-stage tool not yet available"` (or equivalent), per FR-012.
3. **Expect**: no `Outcome` rows exist for the blocked conditions — confirming the data-model.md invariant that a blocked condition contributes zero outcomes rather than placeholders.

## Scenario D — determinism (SC-005)

1. Run `python run.py --axis infer` twice, and `python run.py --axis decide` twice, each against the same scenario set and same pinned model version.
2. **Expect**: every Outcome with `grading_method: "mechanical"` has an identical `classification` across both runs of each axis. (Outcomes with `grading_method: "judged"` are not required to be bit-identical — only the mechanical majority is held to this bar, per FR-009.)

## Pass/fail

Scenarios A, A2, and D together are the bar for calling this feature done — a result exists for both currently-unblocked axes, and each one's mechanically-gradable portion is reproducible. Scenario B (outsider trust) and Scenario C (blocked-axis correctness) are real acceptance criteria, not optional — but their outcome is qualitative judgment and status-field correctness, not a number to hit.
