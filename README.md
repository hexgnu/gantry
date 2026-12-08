# Gantry

Gantry is a neurosymbolic **grounding layer for AI inference**: a single
specification compiles down into four verifiable pipeline stages so that
an AI-assisted decision in a regulated industry ships with a
machine-checked proof that it followed policy — not just a log claiming it
did.

```
GSL spec -> INFER (Datalog/RETE) -> SOLVE (ASP/SMT) -> DECIDE (policy) -> PROVE (Lean 4)
```

- **Infer** — derive facts from raw/LLM-extracted input via incremental
  Datalog evaluation.
- **Solve** — check feasibility / optimize under constraints via Answer
  Set Programming (Clingo) for discrete choice and SMT (Z3/cvc5) for
  theory-laden arithmetic.
- **Decide** — apply business/compliance policy via a native,
  DMN-inspired decision-table engine with full execution traces.
- **Prove** — certify the decision against stated invariants via Lean 4,
  producing an artifact a third party can check without trusting Gantry's
  runtime.

Primary implementation language: Rust (see
[ADR-0002](docs/adr/0002-rust-as-primary-language.md)).

## Status

Pre-implementation. This repo currently holds the architecture decisions,
pipeline specification, and market/competitive research that precede
writing the engine — see the links below before writing code against it.

## Beachhead

v1 targets **insurance underwriting and claims decisioning** — see
[ADR-0010](docs/adr/0010-beachhead-vertical-insurance.md) for why, over
financial services, healthcare, and legal.

## Repo map

- `docs/adr/` — architecture decision records (numbered, immutable once
  Accepted; start at [0001](docs/adr/0001-record-architecture-decisions.md)).
- `docs/spec/pipeline-spec.md` — the GSL language sketch and the shared
  Fact/Term IR that every stage lowers to/from. Ground truth for the
  engine; keep it current as design evolves.
- `docs/research/market-sizing.md` — TAM/SAM/SOM analysis, regulated-
  vertical framing, with sourcing and confidence notes.
- `docs/research/competitive-landscape.md` — direct/adjacent competitors,
  technical state of the art, open-source building-block assessment, white
  space, and key risks.
- `crates/` — Cargo workspace, one crate per pipeline concern (layout
  rationale: [ADR-0008](docs/adr/0008-repo-workspace-structure.md)):
  `gantry-core` (IR) · `gantry-lang` (GSL compiler) · `gantry-infer` ·
  `gantry-solve` · `gantry-decide` · `gantry-prove` · `gantry-cli`.
- `examples/` — worked GSL programs (currently illustrative of target
  syntax, not yet parseable — see `insurance_claim_routing.gsl`).

## Reading order for a new contributor

1. `docs/adr/0003-unified-pipeline-dsl.md` — the core architectural bet.
2. `docs/spec/pipeline-spec.md` — what that bet actually requires building.
3. `docs/adr/0004` through `0007` — the per-stage technology decisions.
4. `docs/research/competitive-landscape.md` §3 — which building blocks are
   safe to adopt vs. need to be built from scratch.
5. `docs/adr/0010-beachhead-vertical-insurance.md` — who we're building
   this for first, and why.
