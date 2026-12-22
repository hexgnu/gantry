# Implementation Plan: Fact Grounding Log

**Branch**: `001-fact-grounding-log` | **Date**: 2026-12-08 | **Re-planned**: 2026-12-21 (OCaml) | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `/specs/001-fact-grounding-log/spec.md`

**Re-plan note**: this plan was originally written under ADR-0002 (Rust)/
ADR-0008 (Cargo workspace), both superseded by
[ADR-0011](../../docs/adr/0011-ocaml-as-primary-language.md). The prior
revision flagged itself "do not implement against this plan as written"
pending two things: a real OCaml workspace layout to target (now
[ADR-0021](../../docs/adr/0021-dune-workspace-layout.md), scaffolded) and
Phase 0 research re-decided for OCaml (now done, in
[research.md](./research.md)'s Storage engine choice and MCP SDK choice
sections, 2026-12-21). Both blockers are cleared; this revision updates
Technical Context and Project Structure to match. The functional design
(two-table EAVT index, MCP tool surface, provenance_class/asof/
valid_until, plus the Attribute Schema/Caller Channel/Source Span
entities added in the same 2026-12-21 review) is unchanged and carries
over directly from [data-model.md](./data-model.md).

## Summary

Build an append-only, EAVT-style (entity-attribute-value-transaction)
fact log as an OCaml library (`lib/factlog`), exposed to AI agents as a
local MCP server (`bin/mcp`, fronted by a thin TypeScript protocol shim —
see Technical Context) with a small set of focused tools (assert one or
many facts; read current/point-in-time/historical state; trace a fact's
provenance; discover entities/schema). This is Gantry's smallest
demoable "grounding" product — deliberately scoped below the full
Infer/Solve/Decide pipeline — meant to validate that developers building
LLM agents actually want their agent's claims grounded in an auditable,
immutable fact store before further investment in the heavier
Clingo/Z3/reasoning-backend integration work.

## Technical Context

**Language/Version**: OCaml (per [ADR-0011](../../docs/adr/0011-ocaml-as-primary-language.md)) for the fact log itself (`lib/factlog`, `lib/mcp`, `bin/mcp`) — no FFI surface, consistent with ADR-0021's isolation of FFI/subprocess concerns to `lib/reasoning_backend` alone. TypeScript for the MCP protocol shim only (`shim/gantry-mcp/`, see Primary Dependencies) — this is a protocol-framing component with no business logic in it, not the core engine, the same scope carve-out `specs/002`'s Python benchmark harness already uses (ADR-0002/0011's core-engine mandate scopes the engine, not tooling/framing around it).

**Primary Dependencies**: None beyond the existing OCaml toolchain for `lib/factlog`/`lib/mcp`/`bin/mcp` — no embedded database library, literal or otherwise (research.md's Storage engine choice: in-memory two-table structure + append-only log file, zero new dependency). `@modelcontextprotocol/sdk` (official TypeScript MCP SDK) for `shim/gantry-mcp/` — the only new dependency this feature introduces anywhere, confined to a component with no fact-log logic in it (research.md's MCP SDK choice).

**Storage**: In-memory two-table structure (an EAVT-ordered fact index, and a transaction/provenance log), durable via a flat append-only log file replayed on startup, plus two startup-loaded, operator-managed tables (Attribute Schema, Caller Channel) — see [data-model.md](./data-model.md) and research.md's Storage engine choice.

**Testing** (as built — no ppx_expect/inline expect-tests anywhere, contrary to this plan's original sketch): `dune runtest` runs `lib/factlog/test/test_factlog.ml` (unit checks plus qcheck property tests over the append-only/time-travel invariants, e.g. "a later assertion never changes an earlier transaction's as-of value"), `lib/mcp/test/test_mcp.ml` (decode-layer golden tests: raw request JSON straight into `Mcp.handle`, pinning the fail-closed contract — wrong-typed fields are named errors, never silent defaults — the epoch-seconds timestamp rule, and the `enum_value_not_allowed` error family), and a cram test on `bin/mcp` (`fail_closed.t`); `node --test` covers `shim/gantry-mcp/`'s protocol/transport layer (8 tests incl. child-death and call-timeout handling).

**Target Platform**: Developer workstation (Linux/macOS), run as two local long-lived processes chained over stdio — the TypeScript shim speaks real MCP to the agent on one stdio pair, and its own small JSON contract to the OCaml `bin/mcp` binary on the other (research.md's Transport section) — matches the spec's "local-first, single-node" scope (FR-011).

**Project Type**: Two projects — `lib/factlog` + `lib/mcp` + `bin/mcp` added to the existing OCaml dune workspace (not a new workspace), and `shim/gantry-mcp/` as a new, separate, minimal TypeScript project at the repo root (sibling to `benchmarks/grounding/`, following the same non-OCaml-tooling-lives-outside-the-workspace precedent `specs/002` already established, and consistent with ADR-0021's "non-OCaml components live outside lib/bin" principle for the reasoning-backend boundary — here inverted, a frontend wrapping the OCaml binary rather than a backend the OCaml binary shells out to, but the isolation reasoning is the same).

**Performance Goals**: Assert/query round-trips under ~50ms at up to ~100k facts on a single developer machine — a comfortable default for an interactive agent tool call, not a production SLA.

**Constraints**: Never mutate or delete a recorded fact (FR-003) — this is the one hard invariant the whole feature exists to uphold; every other constraint is negotiable, this one is not. No authentication/identity system beyond an explicit caller-supplied identity string, gated by a server-side Caller Channel ceiling (FR-002, FR-008, FR-013). No multi-node/distribution concerns (FR-011). `llm_extracted` facts require a verified Source Span (FR-014). Unknown attributes/value-kind mismatches are rejected against a versioned Attribute Schema (FR-012).

**Scale/Scope**: Single developer's local agent workload; order of 10k–100k facts for v1, not enterprise production volume (explicit MVP descope, see spec Assumptions).

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

No project constitution has been ratified yet — `.specify/memory/constitution.md` is still the unfilled template (no `/speckit-constitution` run). In its absence, this plan is checked against the project's existing Accepted/Proposed ADRs as the de facto constraints:

- **[ADR-0011](../../docs/adr/0011-ocaml-as-primary-language.md) (OCaml as primary language)** — satisfied; `lib/factlog`/`lib/mcp`/`bin/mcp` are pure OCaml, no FFI, no exception needed. The one new dependency this feature introduces at all (`@modelcontextprotocol/sdk`) is confined to `shim/gantry-mcp/`, a protocol-framing component outside the core-engine scope ADR-0011 governs — same carve-out reasoning as `specs/002`'s Python harness.
- **[ADR-0021](../../docs/adr/0021-dune-workspace-layout.md) (dune workspace layout)** — satisfied; `lib/factlog` depends only on `core` for Fact/Provenance/Validity shapes (no other internal dependency, as the ADR specifies), and `lib/mcp` is the thin binding layer over `infer`/`decide`/`factlog`'s public APIs the ADR anticipated, here exercising only `factlog` since this feature doesn't touch Infer/Decide.
- **[ADR-0008](../../docs/adr/0008-repo-workspace-structure.md) (FFI isolated to specific concerns, superseded by ADR-0021 but same principle)** — satisfied; no FFI anywhere in this feature's OCaml code, consistent with FFI/subprocess surfaces staying isolated to `lib/reasoning_backend` alone.
- **[ADR-0018](../../docs/adr/0018-provenance-class-validity-window.md) (provenance class + validity window)** — satisfied; `Fact`'s `provenance_class`/`asof`/`valid_until` fields and this revision's Caller Channel/Attribute Schema ceiling rule (FR-013) and Source Span requirement (FR-014) are exactly the mechanism ADR-0018 anticipated for downstream consumers (the Infer-stage grounding gate, specs/003's Decide-stage evaluation) to tell a trustworthy fact from an untrustworthy or stale one.

No violations identified. Complexity Tracking is empty accordingly. **Recommendation**: ratify a real constitution via `/speckit-constitution` before this grows past a single feature — the ADRs are a reasonable stand-in for one feature, not a long-term substitute.

**Post-Phase-1 re-check**: design artifacts (data-model.md, contracts/, quickstart.md) introduce no new dependency, FFI, or IR divergence beyond what Phase 0 research already justified — `@modelcontextprotocol/sdk` remains the only new dependency anywhere in this feature, confined to `shim/gantry-mcp/`, isolated from the OCaml workspace entirely. Gate still passes.

## Project Structure

### Documentation (this feature)

```text
specs/001-fact-grounding-log/
├── plan.md              # This file (/speckit-plan command output)
├── research.md          # Phase 0 output (/speckit-plan command)
├── data-model.md        # Phase 1 output (/speckit-plan command)
├── quickstart.md        # Phase 1 output (/speckit-plan command)
├── contracts/           # Phase 1 output (/speckit-plan command)
└── tasks.md             # Phase 2 output (/speckit-tasks command - NOT created by /speckit-plan)
```

### Source Code (repository root)

```text
lib/
├── core/                   # existing — shared GADT IR (ground/is_current, Core.value,
│                           # Core.decimal), reused here for Fact value/provenance shapes
├── factlog/                # THIS FEATURE — was a one-line stub at plan time (ADR-0021); now built (plus lib/factlog/test/):
│   ├── dune
│   ├── factlog.ml          # Fact index + Transaction log tables (append-only write path,
│   │                       # current/as-of/history/provenance read paths), Attribute Schema
│   │                       # + Caller Channel tables loaded from a versioned config file at
│   │                       # startup, the FR-013 effective-provenance-class ceiling
│   │                       # computation, and the FR-014 Source Span mechanical checks
│   └── factlog.mli         # Abstract fact-log handle, same interface-boundary discipline
│                           # core.mli/decide.mli already established this session — a
│                           # caller gets a Fact only via assert_fact's own validation path,
│                           # not by constructing one directly
├── mcp/                    # THIS FEATURE — was a one-line stub at plan time (ADR-0021); now built (mcp.ml + mcp.mli, plus lib/mcp/test/):
│   ├── dune                # depends on factlog (not infer/decide — this feature doesn't
│   │                       # touch either)
│   └── mcp.ml              # translates factlog's OCaml API to/from the stdin/stdout JSON
│                           # contract /contracts/mcp-wire.md defines, for bin/mcp to speak
├── lang/ infer/ decide/ reasoning_backend/   # existing, untouched by this feature
bin/
├── cli/ spike/ decide/      # existing, untouched by this feature
└── mcp/                     # THIS FEATURE — NEW executable: a thin stdin/stdout JSON loop
    ├── dune                 # wiring lib/mcp to stdin/stdout, analogous to bin/decide's
    └── main.ml              # shape for specs/003's kernel

shim/
└── gantry-mcp/              # THIS FEATURE — NEW, non-OCaml, sibling to benchmarks/grounding/
    ├── package.json         # @modelcontextprotocol/sdk; owns real MCP protocol/transport/
    │                        # framing toward the agent (Claude Desktop, Claude Code, etc.)
    ├── src/index.ts         # speaks MCP over stdio outward; speaks mcp-wire.md's JSON
    │                        # contract over its own stdio to a spawned bin/mcp child process
    └── tests/
```

**Structure Decision**: `lib/factlog` and `lib/mcp` fill in the two stub libraries ADR-0021 already scaffolded for this feature, rather than introducing new workspace structure — `factlog` depends only on `core` (ADR-0021's stated dependency shape), `mcp` depends only on `factlog` (this feature doesn't exercise `infer`/`decide`). `bin/mcp` is a new, minimal executable (stdin/stdout JSON loop, same shape as `bin/decide`) rather than extending `bin/cli`, since `bin/cli` is specified (ADR-0016) as the full pipeline binary (infer → reasoning_backend → decide) and this feature's MCP server has nothing to do with that pipeline. `shim/gantry-mcp/` is a new top-level, non-OCaml project — not shoehorned into `lib/mcp` — because it owns a genuinely different concern (MCP protocol/transport correctness) in a genuinely different language, the same reasoning `specs/002`'s `benchmarks/grounding/` already established for Python tooling living outside the OCaml workspace.

## Complexity Tracking

> **Fill ONLY if Constitution Check has violations that must be justified**

None — no violations identified (see Constitution Check above).
