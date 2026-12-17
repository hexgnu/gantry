# Implementation Plan: Grounding Benchmark

**Branch**: `002-grounding-benchmark` | **Date**: 2026-12-08 | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `/specs/002-grounding-benchmark/spec.md`

## Summary

Build a Python/pytest evaluation harness, separate from the Rust product workspace, that runs a fixed set of synthetic insurance-claims scenarios against the four Infer-axis conditions (LLM-only, minimal RAG, naive key-value, the real `gantry-mcp` fact log) and classifies every outcome into True/False/Grey-true/Grey-false — mechanically wherever ground truth is directly checkable, via DeepEval only for the unavoidable judged minority. The Solve-axis comparison is fully specified in the same shape but marked not-runnable until a Solve-stage tool exists (ADR-0005, still Proposed).

## Technical Context

**Language/Version**: Python 3.11+, pytest. This is a deliberate departure from the core-engine language mandate — originally [ADR-0002](../../docs/adr/0002-rust-as-primary-language.md) (Rust), now [ADR-0011](../../docs/adr/0011-ocaml-as-primary-language.md) (OCaml) — but not a violation of either: the mandate scopes the *core engine* (IR, compiler, Infer/Decide stages, Solve/reasoning-backend orchestration), not eval/benchmark tooling. The language switch itself doesn't touch this plan; what does is that the Gantry condition's dependency on a real `gantry-mcp` binary (see Constraints below) now depends on `001-fact-grounding-log`'s OCaml retrofit completing first, not its original Rust plan. See Constitution Check below.

**Primary Dependencies**: `DeepEval` (pytest-native grading/CI-gate plumbing, used only for the Grey-band judged slice — see [research.md](./research.md)); an LLM provider SDK for driving the "agent" in every condition; an MCP client for the Gantry condition to call the real `gantry-mcp` server (not a reimplementation); a minimal embedding/similarity library for the RAG baseline.

**Storage**: Scenario definitions and Run/Report outputs as structured files (JSON), versioned by run ID and model/version — no database needed at this scale (see data-model.md).

**Testing**: `pytest`, since DeepEval's grading is itself pytest-based; benchmark runs ARE the test suite for this feature (a run "passes" by producing a complete, well-formed Report, not by hitting a pass/fail accuracy threshold — the accuracy numbers are the finding, not a gate, at this stage).

**Target Platform**: Developer workstation or CI runner with outbound network access to an LLM provider (unlike `001-fact-grounding-log`, which was explicitly local-only, this harness must reach a hosted model for every non-mechanical condition and for Grey-band judging).

**Project Type**: A new, separate Python project (`benchmarks/grounding/`) alongside the existing Cargo workspace — not a new crate, since the language differs; see Project Structure below for why this isn't shoehorned into `crates/`.

**Performance Goals**: Not a latency-sensitive system. The practical goal is a bounded, predictable run: fixed scenario count per run, explicit model/version pinning, deterministic True/False grading (FR-009) — cost and wall-clock budget per run are an implementation-time tuning decision, not a spec commitment, following the same discipline published benchmarks use to stay tractable (LongMemEval: 500 fixed questions; NPHardEval: 900 refreshed instances/month, not unbounded).

**Constraints**: The Gantry condition MUST drive the real `gantry-mcp` binary (ADR/spec from `001-fact-grounding-log`), not a Python reimplementation of the fact log — otherwise the benchmark is evidence about a model of the product, not the product. Mechanical (True/False) grading MUST NOT call an LLM, to satisfy FR-009's determinism requirement.

**Scale/Scope**: Infer-axis: insurance-claims domain only (FR-008), synthetic scenarios with known ground truth. Solve-axis: fully specified, zero scenarios required to run yet (blocked on a Solve-stage tool that doesn't exist).

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

No project constitution has been ratified yet (same situation as `001-fact-grounding-log`'s plan). Checked against existing ADRs:

- **[ADR-0002](../../docs/adr/0002-rust-as-primary-language.md)/[ADR-0011](../../docs/adr/0011-ocaml-as-primary-language.md) (core engine language)** — not violated under either. The core-engine scope boundary is the core engine; this feature is internal eval tooling that never ships to a customer, which is why Python (where DeepEval and the broader eval-library ecosystem actually live) is used instead, regardless of which language the engine itself is in. **Recommendation**: if more tooling like this accumulates, state this scope boundary explicitly in ADR-0011 rather than leaving it implicit.
- **[ADR-0010](../../docs/adr/0010-beachhead-vertical-insurance.md) (insurance beachhead)** — no longer satisfied: ADR-0010 is now superseded by [ADR-0024](../../docs/adr/0024-beachhead-vertical-telecom.md) (telecom field compliance), a decided pivot, not a live-reconsideration note anymore. FR-008's insurance-only scoping (see spec.md's own flag on FR-008) must be revisited before this plan proceeds — this gate should now read as a violation pending that rescoping, not as satisfied.
- **Dependency on `001-fact-grounding-log`** — not a constitution issue, but a real sequencing constraint: the Infer-axis Gantry condition cannot run for real until `gantry-mcp` exists and works. This plan's scenario/harness design can proceed in parallel, but execution of that one condition is blocked until then, exactly like the Solve axis is blocked on ADR-0005.

No violations identified; Complexity Tracking is empty.

**Post-Phase-1 re-check**: design artifacts (data-model.md, contracts/, quickstart.md) introduce no further ADR tension — the only new dependencies (DeepEval, an embedding library, an LLM SDK) are confined to `benchmarks/grounding/`, isolated from the Rust workspace entirely. Gate still passes.

## Project Structure

### Documentation (this feature)

```text
specs/[###-feature]/
├── plan.md              # This file (/speckit-plan command output)
├── research.md          # Phase 0 output (/speckit-plan command)
├── data-model.md        # Phase 1 output (/speckit-plan command)
├── quickstart.md        # Phase 1 output (/speckit-plan command)
├── contracts/           # Phase 1 output (/speckit-plan command)
└── tasks.md             # Phase 2 output (/speckit-tasks command - NOT created by /speckit-plan)
```

### Source Code (repository root)

```text
benchmarks/
└── grounding/                       # NEW — this feature; a separate Python project
    ├── pyproject.toml
    ├── scenarios/
    │   ├── infer/                   # insurance-domain scenario definitions (JSON), FR-008
    │   └── solve/                   # specified now, empty/unrunnable until Solve-stage tool exists
    ├── conditions/
    │   ├── llm_only.py
    │   ├── rag.py                   # minimal semantic index, per research.md
    │   ├── naive_kv.py
    │   ├── gantry_factlog.py        # drives the real gantry-mcp binary over MCP
    │   ├── llm_writes_solver.py     # Solve axis — future
    │   └── gantry_solver.py         # Solve axis — future, calls future Solve-stage tool
    ├── grading/
    │   ├── mechanical.py            # True/False: deterministic diff vs. ground truth, no LLM call
    │   └── judged.py                # Grey-true/Grey-false: DeepEval-backed
    ├── report.py                    # aggregates Outcomes -> Report (data-model.md)
    ├── run.py                       # CLI entrypoint; also pytest-discoverable
    └── tests/
        ├── test_determinism.py      # FR-009 / SC-005
        └── test_blocked_axis.py     # FR-012 — Solve axis reports "blocked," doesn't fake a result

crates/                              # existing Rust workspace — untouched by this feature
```

**Structure Decision**: A separate top-level Python project rather than a new Cargo crate, because the language itself differs (DeepEval and the eval-library ecosystem are Python-native — see research.md) and because this is internal tooling, not a shipped artifact, which is why it sits outside `crates/` rather than bending the Rust workspace to host it. The Gantry condition module (`gantry_factlog.py`) depends on `001-fact-grounding-log`'s `gantry-mcp` binary existing and running; everything else in this feature can be built in parallel with that dependency.

## Complexity Tracking

> **Fill ONLY if Constitution Check has violations that must be justified**

| Violation | Why Needed | Simpler Alternative Rejected Because |
|-----------|------------|-------------------------------------|
| [e.g., 4th project] | [current need] | [why 3 projects insufficient] |
| [e.g., Repository pattern] | [specific problem] | [why direct DB access insufficient] |
