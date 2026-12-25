# Implementation Plan: The Bench of Benchmarks, a Multi-Stage Harness with Failure Attribution

**Branch**: `005-bench-of-benchmarks` | **Date**: 2026-12-22 | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `/specs/005-bench-of-benchmarks/spec.md`

**Note on sequencing**: same discipline 004's plan used: Phase 0 research surfaced one load-bearing finding spec.md's own Assumptions didn't anticipate: a new OCaml→JSON process boundary is required, not just the `Range_clearance` kernel work spec.md already named. See Constitution Check below before reading the rest of this plan.

## Summary

Chain the two real pipeline stages, Decide (`Gate.evaluate_gated`, already process-wrapped as `bin/decide`) and Plan (`Solve.plan_evidence_capture`, a bare OCaml library function with no process boundary yet), into one harness run over a real **Case**: the HVAC CITS 115 standard's six field-verifiable, in-scope clauses (HVAC.1/2/3/4/6/8) evaluated against `datacenter01.lp`'s real equipment inventory. Decide's `cannot_evaluate`-for-missing-evidence outputs become Plan's open-requirement input for real, not by construction. Every stage boundary gets its own recorded `StageOutcome`, compared independently against the Case's own independently-authored expected value; when the final result is wrong, attribution walks the stage order and names the first divergence. Extract and Ground are reported `blocked`, matching the existing harness's `infer`/`solve`-axis convention. New, real kernel work: a `Range_clearance` requirement kind (FR-002a) and (the Phase 0 finding) a new `bin/decide-solve` CLI exposing `plan_evidence_capture` over stdin/stdout JSON, since nothing today lets a Python process feed it an arbitrary open-requirement set.

## Technical Context

**Language/Version**: OCaml (kernel extension: `Range_clearance`, new `bin/decide-solve` CLI) + Python 3.11 (harness, same `benchmarks/grounding` project as specs 002/004's prior art). No new language.

**Primary Dependencies**:
- OCaml side: `lib/decide` (gains `Range_clearance` in `decide.ml`/`decide.mli`, `solve.ml`'s `scope_of` translation, `soundness.lp`'s overlap rules); a new `bin/decide-solve` binary (new, see Constitution Check) depending on `lib/decide` + `lib/decide/solve` + `lib/reasoning_backend`, reusing `Wire`'s JSON codec pattern for the new `open_requirement`/`plan` wire shapes.
- Python side: `benchmarks/grounding`'s existing `models.py`/`report.py`/`run.py` (extended, not replaced): `Axis` gains a `"case"` literal: `run.py --axis case` subprocess-calls the real `bin/decide` (existing, reused unchanged for HVAC.1/3/4/6/8's `required_evidence_present` kind and HVAC.2's new `range_clearance` kind) and the new `bin/decide-solve` (for the Plan stage), exactly as `decide_kernel.py` already subprocess-calls `bin/decide` today.

**Storage**: None new. Same as 002/004: every call is a stateless subprocess invocation over caller-supplied JSON; the Case's independently authored expected values live in a checked-in Python module (`cases/hvac_cits_115.py`), not a database or cache.

**Testing**: `dune build`/`dune runtest` for the new `Range_clearance` kernel work and the new `bin/decide-solve` binary (same real-`clingo`, no-mocked-solver discipline as 004's `test_solve_soundness.ml`/`test_solve_plan.ml`); `pytest` for the Python harness extension, plus the two constructed-divergence Cases SC-002 requires as real, checked-in fixtures (not just narrative acceptance scenarios).

**Target Platform**: Same as 002/004: local developer workstation / CI runner with `clingo` on `PATH` and a local Ollama server (unused by this feature directly: the Case axis has no LLM-only condition, only the two real kernel stages, but the harness's existing `decide`-axis run still depends on it, unaffected by this feature).

**Project Type**: Library + CLI extension. No new top-level OCaml library (extends `lib/decide`); one new, small CLI binary (`bin/decide-solve`) for the reason named in Constitution Check below; `benchmarks/grounding` gains new Python modules (`cases/`, a `StageOutcome`/`CaseReport` addition to `models.py`, `build_case_report` in `report.py`) but is not a new project.

**Performance Goals**: Not measured; no SLA. A full Case run is on the order of 15 Decide-stage subprocess calls (one per HVAC-clause × equipment-instance pairing) plus one Plan-stage call: low tens of subprocess invocations, not a throughput-sensitive path.

**Constraints**: ADR-0022 (no float in replay-sensitive arithmetic): `min_feet`/`max_feet` stay decimal strings on every new wire boundary, exactly as `min_feet` already is on `bin/decide`'s contract. ADR-0014 (fail-closed): the new `bin/decide-solve` CLI must distinguish "sound/plan computed" from "backend unavailable/timeout/malformed" exactly as `Solve.plan_evidence_capture`'s own `result` type already does, never collapsed into a false success. FR-017 (ground truth never derived from the system under test): the Case's expected Decide verdicts and expected Plan output are authored before any kernel call runs, per spec.md's own Assumptions and FR-001's kb_asp_ia cross-check allowance.

**Scale/Scope**: One Case (HVAC CITS 115), six in-scope clauses, ~15 requirement instances against `datacenter01.lp`'s 7 equipment items (3 vents × {HVAC.1, HVAC.2, HVAC.4}, 2 units × HVAC.3, 2 controllers × {HVAC.6, HVAC.8}). `Case` is represented as a list from the start (spec.md's own Assumption) so a second Case needs no redesign, but only one is authored in this feature.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

No project constitution has been ratified yet (same situation as 001/002/003/004's plans). Checked against the real infrastructure this feature chains together, Phase 0 research surfaced **two real findings**, one load-bearing:

- **Load-bearing finding: `plan_evidence_capture` has no process boundary to call from Python.** `bin/decide/main.ml` already exists and already calls `Gate.evaluate_gated` (confirmed by reading it directly): the Decide stage of this feature's Case needs *zero* new OCaml-side CLI work, only new Wire decode support for the `range_clearance` requirement kind (FR-002a). `Solve.plan_evidence_capture`, by contrast, is exercised today only by `bin/spike/decide_solve_demo.ml`, a hand-run demo with five *hardcoded* subcommands (`soundness-sound`, `plan-independent`, etc.), not a stdin-JSON-in/stdout-JSON-out binary that can accept an arbitrary, Decide-derived open-requirement set at runtime. Spec.md's Assumptions named `Range_clearance` as the one piece of new, in-scope kernel work; they did not anticipate this gap, because nothing in spec.md examines *how* a Python process would actually invoke `plan_evidence_capture` for a real, Decide-chained open-requirement set rather than a fixed demo scenario. **This plan adds a second piece of new kernel-adjacent work**: a `bin/decide-solve` binary, structured exactly like `bin/decide/main.ml` (stdin JSON → `Solve.plan_evidence_capture` → stdout JSON, fail-closed decode, same `Wire`-module-sharing discipline), documented in `contracts/solve-cli-contract.md`. This is new process-boundary plumbing, not new planning logic: `Solve.plan_evidence_capture` itself (spec 004, already built/tested/committed) is called unchanged.
- **Minor finding: the existing `Axis` enum's `"solve"` value already means something else.** `benchmarks/grounding/models.py`'s `Axis = Literal["infer", "decide", "solve"]` predates spec 004: per the harness's own README, the `"solve"` axis names a *different*, still-blocked capability ("`lib/reasoning_backend` wired into `Core.invoke_backend`"), not `Solve.plan_evidence_capture` specifically. Reusing `"solve"` for this feature's Case runs would silently conflate two different things under one label. **Resolution**: add a fourth literal, `"case"`, rather than overloading `"solve"`. `run.py --axis case` is new and additive; the existing `--axis infer`/`--axis solve` exit-nonzero behavior is untouched.

Both findings are additive (new binary, new enum value) with no changes to code this feature doesn't own: `Gate.evaluate_gated`, `Decide.evaluate`'s existing two kinds, `Solve.plan_evidence_capture`'s logic, and the existing `decide`/`infer`/`solve` axes are all unchanged.

**Gate decision**: proceed to Phase 0/1 with `bin/decide-solve` and the `"case"` axis named explicitly as new scope, not absorbed silently into "just wiring."

**Post-Phase-1 re-check**: design artifacts (data-model.md, contracts/, quickstart.md) confirm the above is sufficient: no further gaps found. `check_soundness` is deliberately NOT exposed by `bin/decide-solve` (this feature never calls it; exposing unused surface would be scope creep). Gate still passes.

## Project Structure

### Documentation (this feature)

```text
specs/005-bench-of-benchmarks/
├── plan.md              # This file
├── research.md          # Phase 0 output
├── data-model.md         # Phase 1 output
├── quickstart.md        # Phase 1 output
├── contracts/           # Phase 1 output
└── tasks.md             # Phase 2 output (/speckit-tasks, not yet run)
```

### Source Code (repository root): extends existing libraries/harness, one new small binary

```text
lib/decide/
├── decide.ml / decide.mli      # + Range_clearance requirement kind (FR-002a):
│                                  compliant iff min_feet <= measured <= max_feet.
├── solve.ml / solve.mli         # Unchanged logic; scope_of extended to translate
│                                  Range_clearance into ASP facts for soundness checks.
└── wire.ml / wire.mli           # + range_clearance decode/encode (bin/decide's
                                   existing requirement_of_json/verdict_to_json),
                                   + new open_requirement/plan JSON shapes for
                                   bin/decide-solve (new, shared, not duplicated).

lib/reasoning_backend/decide/
└── soundness.lp                 # Overlapping-scope detection extended to cover
                                   range_clearance scopes alongside min_clearance.

bin/
├── decide/main.ml               # Unchanged: already calls Gate.evaluate_gated.
└── decide-solve/                # NEW: stdin-JSON -> Solve.plan_evidence_capture
    ├── main.ml                  #      -> stdout-JSON. Structured like bin/decide/
    └── dune                     #      main.ml; the Phase 0 finding's actual fix.

benchmarks/grounding/
├── models.py                    # Axis gains "case"; + StageOutcome, + CaseReport
│                                  (new dataclasses; Outcome/Report untouched).
├── report.py                    # + build_case_report, same conventions as
│                                  build_report (explicit null vs 0.0, no
│                                  fabricated figures for blocked stages).
├── run.py                       # + run_case_axis(), wired into --axis case.
├── cases/
│   └── hvac_cits_115.py         # NEW: the one real Case, HVAC.1/2/3/4/6/8
│                                  against datacenter01.lp, independently authored expected
│                                  Decide verdicts + expected Plan output.
└── conditions/
    └── decide_solve_cli.py       # NEW: subprocess wrapper for bin/decide-solve,
                                    the Plan-stage analog of decide_kernel.py.
```

**Structure Decision**: extend `lib/decide`/`lib/reasoning_backend` in place (no new OCaml library); one new, minimal CLI binary (`bin/decide-solve`) for the Phase-0-identified process-boundary gap; extend `benchmarks/grounding` in place (no parallel harness). This matches 004's own "extend existing libraries, one new spike/binary only where a real gap demands it" structure decision.

## Known Gaps (carried into tasks.md, not re-litigated per-task here)

1. **`bin/decide-solve` exposes only `plan_evidence_capture`, not `check_soundness`.** This feature's Case never calls soundness-checking; wiring it too would be unused surface. A future feature that needs it builds that CLI surface when a real caller needs it: same "wrap a process boundary only once something real needs one" discipline 004's Known Gap #2 already names.
2. **One Case only (HVAC CITS 115).** `Case` is list-shaped per spec.md's own Assumption, but no second Case (the Level 3 DC power guideline, CrimpAnalysis's PUB 77355) is authored here.
3. **No caching of the Plan-stage subprocess result.** Every Case run re-invokes `bin/decide-solve`, exactly as every Decide-stage call re-invokes `bin/decide` today: consistent with the existing harness's stateless-subprocess-per-call convention, not a new limitation this feature introduces.
4. **Extract/Ground stay `blocked`.** Named explicitly in spec.md's own scope boundary; not revisited here.

## Complexity Tracking

*No Constitution Check violations require justification: both findings above are additive new scope (a binary, an enum value), not deviations from an existing contract.*
