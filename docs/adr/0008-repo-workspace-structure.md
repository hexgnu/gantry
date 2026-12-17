# ADR-0008: Cargo Workspace Layout

## Status
Superseded by [ADR-0021](0021-dune-workspace-layout.md)

## Context
Four independently-testable pipeline stages (ADR-0004–0007), a shared IR
and compiler frontend (ADR-0003), and a CLI/orchestration layer need a
crate boundary structure that (a) lets each stage build and test in
isolation, (b) keeps FFI-heavy crates (Clingo, Z3/cvc5, Lean subprocess)
isolated so their build/link requirements don't leak into crates that
don't need them, and (c) leaves room for a future multi-tenant service
without a rewrite.

## Decision
A single Cargo workspace, one crate per pipeline concern:

- `gantry-core` — shared Fact/Term IR, provenance types, no FFI deps.
- `gantry-lang` — GSL parser + lowering passes to each stage's IR; depends
  on `gantry-core` only.
- `gantry-infer` — incremental Datalog/RETE-style engine (ADR-0004).
- `gantry-solve` — ASP (Clingo FFI) + SMT (Z3/cvc5) backends (ADR-0005);
  FFI/linking isolated here.
- `gantry-decide` — DMN-inspired decision-table engine (ADR-0006).
- `gantry-prove` — Lean 4 subprocess bridge + proof-obligation translation
  (ADR-0007).
- `gantry-cli` — binary crate wiring the pipeline end-to-end; the only
  crate that depends on all of the above.

Integration/example GSL programs live under `/examples`, not inside any
crate, so they can be run against the CLI without becoming a compile-time
dependency.

## Consequences
- Each FFI-heavy crate (`gantry-solve`, `gantry-prove`) can be built/tested
  in isolation (feature-gated if needed) without requiring Clingo/Z3/Lean
  installed for contributors only touching `gantry-infer` or
  `gantry-decide`.
- `gantry-core` and `gantry-lang` having zero FFI dependencies keeps the
  IR/compiler fast to iterate on and easy to fuzz/property-test.
- This layout anticipates (but does not build) a future service wrapper —
  `gantry-cli` could later be joined by a `gantry-server` crate without
  touching the stage crates.
