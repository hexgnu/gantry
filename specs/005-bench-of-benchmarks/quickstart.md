# Quickstart: Validating the Bench of Benchmarks

Describes the validation scenarios this feature implements. All scenarios below run today; each was confirmed during implementation (`dune build`/`dune runtest` and `.venv/bin/python -m pytest tests/` both pass, and the real Case currently reports full agreement end to end).

## Prerequisites

- `dune build` from the repo root (builds the new `bin/decide-solve` alongside everything else).
- `clingo` on `PATH` (unchanged provisioning, per the ADR-0023 spike).
- `benchmarks/grounding`: `uv sync`, same as specs 002/004.

## Scenario A: the real HVAC CITS 115 Case produces distinct per-stage outcomes (User Story 1, acceptance scenario 1)

```bash
cd benchmarks/grounding
.venv/bin/python run.py --axis case
```

**Expect**: `report-case.json` contains one `StageOutcome` per HVAC.1/2/3/4/6/8 × equipment-instance pairing (Decide stage, ~15 entries) plus exactly one `StageOutcome` for the Plan stage's resulting capture plan, each independently inspectable, never a single merged figure (SC-001).

## Scenario B: the chain is real, not two independent runs (acceptance scenario 2)

Inspect `report-case.json`'s Plan-stage `StageOutcome.actual`: the `open_requirements` it was computed from must be exactly the set of requirement ids whose Decide-stage `StageOutcome.actual.verdict == "cannot_evaluate"` for missing evidence, confirmed by cross-referencing the two stages' outcomes in the same report, not by re-deriving anything.

## Scenario C: Decide-stage divergence is attributed to Decide (User Story 2, acceptance scenario 1)

A constructed Case fixture (`cases/` test fixture, not `hvac_cits_115.py` itself) with one requirement whose Case-authored `expected_decide` verdict is deliberately wrong relative to what the real kernel will compute from the Case's own evidence.

```bash
.venv/bin/python -m pytest tests/test_case_attribution.py -k decide_divergence
```

**Expect**: `CaseReport.attribution.attributed_stage == "decide"`, naming the specific `requirement_id` and the actual-vs-expected verdict (SC-002).

## Scenario D: Plan-stage divergence is attributed to Plan, not Decide (acceptance scenario 2)

A constructed Case fixture where every `expected_decide` entry matches what the real kernel computes, but `expected_plan` is deliberately wrong (e.g. claims a capture count the real minimum-cost plan will not produce).

```bash
.venv/bin/python -m pytest tests/test_case_attribution.py -k plan_divergence
```

**Expect**: `CaseReport.attribution.attributed_stage == "plan"`. Decide's internal self-consistency with the (wrong) Plan expectation does not mask the real divergence (SC-002, and spec.md's edge case about internal agreement not implying correctness).

## Scenario E: full agreement reports no attribution (acceptance scenario 3)

```bash
.venv/bin/python -m pytest tests/test_case_attribution.py -k full_agreement
```

**Expect**: `CaseReport.attribution is None`. Agreement at every boundary is recorded as exactly that, never a fabricated "stage 0" placeholder.

## Scenario F: Extract and Ground are honestly blocked (SC-003)

```bash
.venv/bin/python -c "import json; r = json.load(open('report-case.json')); so = [s for s in r['case_report']['stage_outcomes'] if s['stage'] in ('extract','ground')]; print(so)"
```

**Expect**: every `extract`/`ground` `StageOutcome` has `blocked=True` and a non-empty `blocked_reason` naming why (no Extract/Ground implementation exists yet), never a fabricated pass/fail.

## Scenario G: zero open requirements still records a real (empty) Plan outcome (edge case)

A constructed Case fixture where every requirement is already decidable (no `cannot_evaluate` results at all).

```bash
.venv/bin/python -m pytest tests/test_case_attribution.py -k empty_plan
```

**Expect**: the Plan-stage `StageOutcome` is still present, `actual.total_captures == 0`, `matched` is a real boolean (not omitted "because there was nothing to plan", spec.md's own edge case).

## Scenario H: a Case whose own authored expectations contradict each other is surfaced as exactly that (spec.md's first Edge Case)

A constructed Case fixture where `expected_decide` marks a requirement already-decided (`non_compliant`/`compliant`), yet `expected_plan` nonetheless treats that same requirement as settled/open.

```bash
.venv/bin/python -m pytest tests/test_case_attribution.py -k inconsistent_expectations
```

**Expect**: `CaseReport.authoring_errors` is non-empty and names the specific contradiction: a Case-authoring error, never silently resolved in either stage's favor.

## Known-incomplete, named rather than silently passed over

- Only one real Case (`hvac_cits_115`) ships; Scenarios C/D/E/G above use small constructed fixtures, not the real Case, precisely because a real standard's content can't be cheaply mutated to deliberately diverge without corrupting the real ground truth (plan.md Known Gap #2).
- `check_soundness` is not reachable through any CLI this feature adds (Known Gap #1): no quickstart scenario exercises it.
- No cache: every Scenario above re-invokes `bin/decide`/`bin/decide-solve` as real subprocesses each run (Known Gap #3).
