# Implementation Plan: Fact Grounding Log

**Branch**: `001-fact-grounding-log` | **Date**: 2026-12-08 | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `/specs/001-fact-grounding-log/spec.md`

**Superseded-tooling note (added, not yet re-planned):** this plan's
Technical Context, dependency choices (`rmcp`, `redb`), Constitution
Check, and Project Structure (Cargo `crates/`) below were written under
ADR-0002 (Rust)/ADR-0008 (Cargo workspace), both superseded by
[ADR-0011](../../docs/adr/0011-ocaml-as-primary-language.md). This
feature is also what ADR-0011 itself cited as evidence Gantry isn't
statically linked into an LLM runtime — so it should not ship in the
language that citation argued against. Do not implement against this
plan as written; re-run Phase 0/1 planning once the pending dune-workspace
ADR (supersedes ADR-0008, tracked separately) exists, so Project
Structure below has a real OCaml target to point at instead of
`crates/gantry-factlog/`. The functional design (two-table EAVT index,
MCP tool surface, provenance_class/asof/valid_until fields now in
[data-model.md](./data-model.md)) is unaffected and carries over directly.

## Summary

Build an append-only, EAVT-style (entity-attribute-value-transaction) fact log as a standalone Rust library, exposed to AI agents as a local MCP server with a small set of focused tools (assert a fact; read current/point-in-time/historical state; trace a fact's provenance). This is Gantry's smallest demoable "grounding" product — deliberately scoped below the full Infer/Solve/Decide/Prove pipeline (ADR-0003–0007) — meant to validate that developers building LLM agents actually want their agent's claims grounded in an auditable, immutable fact store before further investment in the heavier Clingo/Z3/Lean integration work.

## Technical Context

**Language/Version**: Rust, stable toolchain, workspace edition 2021 (per [ADR-0002](../../docs/adr/0002-rust-as-primary-language.md) — no exception needed; this feature has no FFI surface at all).

**Primary Dependencies**: `rmcp` (official Rust MCP SDK, `modelcontextprotocol/rust-sdk`, v3.6.0+, tokio-based) for the tool-call transport/protocol; `redb` (pure-Rust embedded, ACID, single-file KV store) for the fact log's persistence. See [research.md](./research.md) for why each was chosen over the alternatives considered.

**Storage**: `redb`, single local file, two tables (an EAVT-ordered fact index, and a transaction/provenance log) — see [data-model.md](./data-model.md).

**Testing**: `cargo test` for the `gantry-factlog` library (unit + property tests over the append-only/time-travel invariants), plus contract tests against the MCP tool schemas in `/contracts/`.

**Target Platform**: Developer workstation (Linux/macOS), run as a local long-lived process over MCP's stdio transport — matches the spec's "local-first, single-node" scope (FR-011).

**Project Type**: Library + local server binary, added to the existing Cargo workspace (not a new project).

**Performance Goals**: Assert/query round-trips under ~50ms at up to ~100k facts on a single developer machine — a comfortable default for an interactive agent tool call, not a production SLA.

**Constraints**: Never mutate or delete a recorded fact (FR-003) — this is the one hard invariant the whole feature exists to uphold; every other constraint is negotiable, this one is not. No authentication/identity system beyond an explicit caller-supplied identity string (FR-002, FR-008). No multi-node/distribution concerns (FR-011).

**Scale/Scope**: Single developer's local agent workload; order of 10k–100k facts for v1, not enterprise production volume (explicit MVP descope, see spec Assumptions).

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

No project constitution has been ratified yet — `.specify/memory/constitution.md` is still the unfilled template (no `/speckit-constitution` run). In its absence, this plan is checked against the project's existing Accepted/Proposed ADRs as the de facto constraints:

- **[ADR-0002](../../docs/adr/0002-rust-as-primary-language.md) (Rust as primary language)** — satisfied; this feature is pure Rust, no exception needed.
- **[ADR-0008](../../docs/adr/0008-repo-workspace-structure.md) (FFI isolated to specific crates)** — satisfied; the new `gantry-factlog` and `gantry-mcp` crates introduce zero FFI dependencies (this is why `redb` was chosen over `rusqlite`/SQLite — see research.md — and why `gantry-solve`/`gantry-prove` remain the only FFI-bearing crates).
- **[ADR-0003](../../docs/adr/0003-unified-pipeline-dsl.md) (shared Fact/Term IR)** — this feature's EAVT store is the concrete persistence substrate the Infer stage will eventually read/write through, not a competing representation; `gantry-core`'s IR types are reused for fact shapes rather than inventing a parallel one.

No violations identified. Complexity Tracking is empty accordingly. **Recommendation**: ratify a real constitution via `/speckit-constitution` before this grows past a single feature — the ADRs are a reasonable stand-in for one feature, not a long-term substitute.

**Post-Phase-1 re-check**: design artifacts (data-model.md, contracts/, quickstart.md) introduce no new dependency, FFI, or IR divergence beyond what Phase 0 research already justified — `redb` and `rmcp` remain the only new dependencies, both pure-Rust/Rust-native, both confined to the two new crates. Gate still passes.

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
crates/
├── gantry-core/            # existing — shared Fact/Term IR types, reused here for fact shapes
├── gantry-factlog/         # NEW — the EAVT engine: redb-backed storage, transaction/provenance
│   ├── src/
│   │   ├── lib.rs
│   │   ├── store.rs        # redb table definitions, append-only write path
│   │   ├── query.rs        # current / as-of / history / provenance read paths
│   │   └── types.rs        # Fact, Transaction, Entity, ProvenanceRecord
│   └── tests/
│       └── time_travel.rs  # property tests over the append-only/time-travel invariants
├── gantry-mcp/             # NEW — local MCP server binary exposing the tool contracts
│   ├── src/
│   │   ├── main.rs
│   │   └── tools.rs        # assert_fact / get_current / get_as_of / get_history / get_provenance
│   └── tests/
│       └── contract.rs     # tool-schema contract tests against /contracts/
├── gantry-lang/ gantry-infer/ gantry-solve/ gantry-decide/ gantry-prove/ gantry-cli/  # existing, untouched by this feature
```

**Structure Decision**: Two new crates added to the existing workspace rather than a new top-level project — `gantry-factlog` as a pure library with zero FFI (consistent with keeping FFI isolated to `gantry-solve`/`gantry-prove` per ADR-0008), and `gantry-mcp` as the thin server binary that depends on it. `gantry-infer`'s future Datalog engine will depend on `gantry-factlog` directly once built, rather than this feature anticipating that integration now.

## Complexity Tracking

> **Fill ONLY if Constitution Check has violations that must be justified**

| Violation | Why Needed | Simpler Alternative Rejected Because |
|-----------|------------|-------------------------------------|
| [e.g., 4th project] | [current need] | [why 3 projects insufficient] |
| [e.g., Repository pattern] | [specific problem] | [why direct DB access insufficient] |
