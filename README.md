# Gantry

Gantry is a neurosymbolic **grounding layer for AI inference**: a single
specification compiles down into a typed pipeline so that an AI-assisted
decision ships with a deterministic, replayable, structurally-sound
decision trail — not just a log claiming it followed policy.

```
GSL spec -> INFER (typed grounding gate) -> SOLVE/reason (pluggable, shelled out) -> DECIDE (policy, structurally checked)
```

- **Infer** — ground raw/LLM-extracted input into a GADT-indexed IR that
  encodes "grounded before trusted" as a type-level state machine
  (`ungrounded -> grounded -> decide_approved`), not a runtime convention
  — see [ADR-0011](docs/adr/0011-ocaml-as-primary-language.md).
- **Solve / reason** — a pluggable, shelled-out reasoning backend (Clingo/
  Z3 today; possibly an LLM-based reasoning agent later) whose output must
  re-enter the typed gate before anything downstream trusts it — see
  [ADR-0013](docs/adr/0013-reasoning-agent-pluggable-backend.md).
- **Decide** — apply business/compliance policy via a native,
  DMN-inspired decision-table engine with full execution traces, plus
  mandatory structural checks (exhaustiveness, non-overlap, non-
  contradiction) on the rule set itself.

A prior fourth stage (Prove, via Lean 4 proof certificates) was dropped
from v1 — see [ADR-0012](docs/adr/0012-drop-prove-lean4-stage.md) for why
machine-checked proof doesn't deliver the trust claim it was meant to.

Primary implementation language: OCaml (see
[ADR-0011](docs/adr/0011-ocaml-as-primary-language.md), superseding the
original Rust decision in
[ADR-0002](docs/adr/0002-rust-as-primary-language.md)).

## Status

Pre-implementation. This repo currently holds the architecture decisions,
pipeline specification, and market/competitive research that precede
writing the engine — see the links below before writing code against it.

## Beachhead

v1 targets **telecom field compliance** — guiding field technicians
through compliance-bound installation/maintenance work, where required
next steps are re-derived as new on-site facts are discovered — see
[ADR-0024](docs/adr/0024-beachhead-vertical-telecom.md), backed by a real
design-partner relationship (Onevizion) rather than desk research.
Insurance (the original beachhead, ADR-0010) is demoted to not-pursued;
see ADR-0024 for why a live relationship beat it.

## Repo map

- `docs/adr/` — architecture decision records (numbered, immutable once
  Accepted; start at [0001](docs/adr/0001-record-architecture-decisions.md)).
- `docs/spec/pipeline-spec.md` — the GSL language sketch and the shared
  Fact/Term IR that every stage lowers to/from. Ground truth for the
  engine; keep it current as design evolves.
- `docs/research/market-sizing.md` — TAM/SAM/SOM analysis, regulated-
  vertical framing, with sourcing and confidence notes. **Insurance-
  beachhead-era research; the vertical has since changed (ADR-0024) —
  read as historical context, not current targeting.**
- `docs/research/competitive-landscape.md` — direct/adjacent competitors,
  technical state of the art, open-source building-block assessment, white
  space, and key risks. **Same caveat — insurance-specific, and §3's
  build-vs-adopt analysis is Rust-crate-specific, predating ADR-0011's
  OCaml switch.**
- `lib/` / `bin/` — the dune workspace per
  [ADR-0021](docs/adr/0021-dune-workspace-layout.md) (`lib/core` ·
  `lib/lang` · `lib/infer` · `lib/decide` · `lib/reasoning_backend` ·
  `lib/factlog` · `lib/mcp` · `bin/cli`), superseding the pre-OCaml-switch
  Cargo workspace (ADR-0008, removed). `lib/core`, `lib/decide`, and
  `lib/reasoning_backend` hold real spike logic; the rest are
  doc-comment stubs awaiting their feature (`lib/factlog` is spec 001,
  `lib/infer`'s `ground`/`is_current` currently lives in `lib/core` as a
  pre-ADR-0021 spike, not yet moved).
- `bin/spike/` — throwaway spikes validating specific ADR claims against
  real compilers/solvers/models, not the production pipeline binary
  (that's `bin/cli`).
- `examples/` — worked GSL programs (currently illustrative of target
  syntax, not yet parseable — see `insurance_claim_routing.gsl`).

## Reading order for a new contributor

1. `docs/adr/0011-ocaml-as-primary-language.md` — the language and the
   GADT-indexed grounding-gate idea everything else builds on.
2. `docs/adr/0016-unified-pipeline-dsl-v2.md` — the core architectural bet
   (supersedes the original `0003`, which is historical record only).
3. `docs/spec/pipeline-spec.md` — what that bet actually requires building.
4. `docs/adr/0004`/`0005` (Infer/Solve technology choices, amended by
   `0013`/`0023`), `docs/adr/0017` (Decide, supersedes `0006`), and
   `docs/adr/0012` (why there's no Prove/Lean4 stage — `0007` is dropped,
   not a live per-stage decision) — the per-stage technology decisions.
5. `docs/adr/0024-beachhead-vertical-telecom.md` — who we're building
   this for first, and why.
