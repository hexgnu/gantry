# Implementation Plan: Grounding Benchmark

**Branch**: `002-grounding-benchmark` | **Date**: 2026-12-08 | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `/specs/002-grounding-benchmark/spec.md`

## Summary

Build a Python/pytest evaluation harness, separate from the OCaml product workspace, that runs a fixed set of synthetic telecom field-compliance scenarios against three axes: the Infer axis (LLM-only, minimal RAG, naive key-value, the real `gantry-mcp` fact log), the Decide axis (the `llm_only` four-rung ladder, bare `decide_kernel`, and `llm_with_decide_tool` — the full roster per FR-013/FR-018/FR-021, not just "LLM-only vs. the kernel"), and the Solve axis (LLM-only, LLM-writes-own-solver-code, Gantry solver-tool). Every outcome classifies into True/False/Grey-true/Grey-false — mechanically wherever ground truth is directly checkable, via DeepEval only for the unavoidable judged minority. The Decide axis is runnable today (specs/003's kernel already exists); the Solve axis is fully specified in the same shape but marked not-runnable until a Solve-stage tool exists (ADR-0005, still Proposed); the Infer axis's Gantry condition is likewise not-runnable until `001-fact-grounding-log`'s `gantry-mcp` exists.

## Technical Context

**Language/Version**: Python 3.11+, pytest. This is a deliberate departure from the core-engine language mandate — originally [ADR-0002](../../docs/adr/0002-rust-as-primary-language.md) (Rust), now [ADR-0011](../../docs/adr/0011-ocaml-as-primary-language.md) (OCaml) — but not a violation of either: the mandate scopes the *core engine* (IR, compiler, Infer/Decide stages, Solve/reasoning-backend orchestration), not eval/benchmark tooling. The language switch itself doesn't touch this plan; what does is that the Gantry condition's dependency on a real `gantry-mcp` binary (see Constraints below) now depends on `001-fact-grounding-log`'s OCaml retrofit completing first, not its original Rust plan. See Constitution Check below.

**Primary Dependencies**: `DeepEval` (pytest-native grading/CI-gate plumbing, used only for the Grey-band judged slice — see [research.md](./research.md)); an LLM provider SDK for driving the "agent" in every condition; an MCP client for the Gantry condition to call the real `gantry-mcp` server (not a reimplementation); a minimal embedding/similarity library for the RAG baseline.

**Storage**: Scenario definitions and Run/Report outputs as structured files (JSON), versioned by run ID and model/version — no database needed at this scale (see data-model.md).

**Testing**: `pytest`, since DeepEval's grading is itself pytest-based; benchmark runs ARE the test suite for this feature (a run "passes" by producing a complete, well-formed Report, not by hitting a pass/fail accuracy threshold — the accuracy numbers are the finding, not a gate, at this stage).

**Target Platform**: Developer workstation or CI runner with outbound network access to an LLM provider (unlike `001-fact-grounding-log`, which was explicitly local-only, this harness must reach a hosted model for every non-mechanical condition and for Grey-band judging).

**Project Type**: A new, separate Python project (`benchmarks/grounding/`) alongside the existing OCaml dune workspace — not a new dune library, since the language differs; see Project Structure below for why this isn't shoehorned into `lib/`.

**Performance Goals**: Not a latency-sensitive system. The practical goal is a bounded, predictable run: fixed scenario count per run, explicit model/version pinning, deterministic True/False grading (FR-009) — cost and wall-clock budget per run are an implementation-time tuning decision, not a spec commitment, following the same discipline published benchmarks use to stay tractable (LongMemEval: 500 fixed questions; NPHardEval: 900 refreshed instances/month, not unbounded).

**Constraints**: The Infer-axis Gantry condition MUST drive the real `gantry-mcp` binary (ADR/spec from `001-fact-grounding-log`), not a Python reimplementation of the fact log — otherwise the benchmark is evidence about a model of the product, not the product. The Decide-axis `decide_kernel`/`llm_with_decide_tool` conditions have the identical constraint one level down: they MUST drive the real `bin/decide` subprocess (SC-011), never reimplement `Decide.evaluate`'s match logic in Python. Mechanical (True/False) grading MUST NOT call an LLM, to satisfy FR-009's determinism requirement.

**Scale/Scope**: Infer-axis: telecom field-compliance domain only (FR-008), synthetic scenarios with known ground truth; Gantry condition blocked on `001-fact-grounding-log`. Decide-axis: same domain, built on specs/003's real requirement kinds (FR-015); runnable today, zero blockers. Solve-axis: fully specified, zero scenarios required to run yet (blocked on a Solve-stage tool that doesn't exist).

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

No project constitution has been ratified yet (same situation as `001-fact-grounding-log`'s plan). Checked against existing ADRs:

- **[ADR-0002](../../docs/adr/0002-rust-as-primary-language.md)/[ADR-0011](../../docs/adr/0011-ocaml-as-primary-language.md) (core engine language)** — not violated under either. The core-engine scope boundary is the core engine; this feature is internal eval tooling that never ships to a customer, which is why Python (where DeepEval and the broader eval-library ecosystem actually live) is used instead, regardless of which language the engine itself is in. **Recommendation**: if more tooling like this accumulates, state this scope boundary explicitly in ADR-0011 rather than leaving it implicit.
- **[ADR-0024](../../docs/adr/0024-beachhead-vertical-telecom.md) (telecom field compliance beachhead, supersedes ADR-0010)** — satisfied: spec.md's FR-008/Input/User Story 3/Assumptions were rescoped from insurance to telecom field-compliance scenarios (job/technician/equipment facts) and FieldOS as the named integration target, resolving the gap flagged earlier.
- **Dependency on `001-fact-grounding-log`** — not a constitution issue, but a real sequencing constraint: the Infer-axis Gantry condition cannot run for real until `gantry-mcp` exists and works. This plan's scenario/harness design can proceed in parallel, but execution of that one condition is blocked until then, exactly like the Solve axis is blocked on ADR-0005. The Decide axis (User Story 2, added in this revision) has no such blocker — `003-telecom-field-compliance`'s `Decide.evaluate` kernel already exists as real code (`lib/decide/decide.ml`).

No violations identified; Complexity Tracking is empty.

**Post-Phase-1 re-check**: design artifacts (data-model.md, contracts/, quickstart.md) introduce no further ADR tension — the only new dependencies (DeepEval, an embedding library, an LLM SDK) are confined to `benchmarks/grounding/`, isolated from the OCaml workspace entirely. Gate still passes.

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
    │   ├── infer/                   # telecom-domain scenario definitions (JSON), FR-008
    │   ├── decide/                  # telecom-domain requirement+evidence scenarios, FR-015
    │   └── solve/                   # specified now, empty/unrunnable until Solve-stage tool exists
    ├── conditions/
    │   ├── llm_only.py                 # Infer axis
    │   ├── llm_only_full_history.py    # Infer axis — FR-025
    │   ├── rag.py                      # minimal semantic index, per research.md
    │   ├── naive_kv.py
    │   ├── fact_log.py                 # drives the real gantry-mcp binary over MCP
    │   ├── llm_only_freeform.py        # Decide axis — FR-018 ladder, rung 1
    │   ├── llm_only_structured.py      # Decide axis — FR-018 ladder, rung 2
    │   ├── llm_only_reasoning.py       # Decide axis — FR-018 ladder, rung 3
    │   ├── llm_only_self_check.py      # Decide axis — FR-018 ladder, rung 4
    │   ├── decide_kernel.py            # Decide axis — calls bin/decide directly, no agent loop
    │   ├── llm_with_decide_tool.py     # Decide axis — FR-021, has decide_kernel as a tool
    │   ├── llm_writes_solver.py        # Solve axis — future
    │   └── solver.py                   # Solve axis — future, calls future Solve-stage tool
    ├── grading/
    │   ├── mechanical.py            # True/False: deterministic diff vs. ground truth, no LLM call
    │   └── judged.py                # Grey-true/Grey-false: DeepEval-backed
    ├── prompts/                      # every condition's prompt text as its own versioned file (FR-022)
    │   ├── llm_only_freeform.txt
    │   ├── llm_only_structured.txt
    │   ├── llm_only_reasoning.txt
    │   ├── llm_only_self_check.txt
    │   └── judge.txt                 # the Decide-axis judge prompt (FR-019/FR-022)
    ├── report.py                    # aggregates Outcomes -> Report (data-model.md)
    ├── run.py                       # CLI entrypoint; also pytest-discoverable
    └── tests/
        ├── test_determinism.py      # FR-009 / SC-005
        └── test_blocked_axis.py     # FR-012 — Solve axis reports "blocked," doesn't fake a result

lib/ bin/                            # existing OCaml dune workspace — untouched by this feature,
                                      # except as the thing decide_kernel.py/fact_log.py call into
```

**Structure Decision**: A separate top-level Python project rather than a new dune library, because the language itself differs (DeepEval and the eval-library ecosystem are Python-native — see research.md) and because this is internal tooling, not a shipped artifact, which is why it sits outside `lib/` rather than bending the OCaml workspace to host it. The Gantry condition modules (`fact_log.py`, `decide_kernel.py`) depend on `001-fact-grounding-log`'s `gantry-mcp` binary and `lib/decide` respectively — the former not yet existing, the latter already real; everything else in this feature can be built in parallel with either dependency.

## Complexity Tracking

> **Fill ONLY if Constitution Check has violations that must be justified**

None — no violations identified (see Constitution Check above).
