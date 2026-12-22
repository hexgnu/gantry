# ADR-0016: Unified Specification Language Compiling to Infer/Solve/Decide (Prove Dropped) — v2

## Status
Accepted — Supersedes [ADR-0003](0003-unified-pipeline-dsl.md)

Implementation status (2026-12-21): the GADT phase lattice this ADR
depends on is 2 of 4 phases implemented — `ungrounded`/`grounded` exist
in `lib/core`; `reasoning_candidate`/`decide_approved` do not exist as
types yet (see [ADR-0019](0019-gadt-phase-lattice.md)). GSL itself
(`lib/lang`) is an unimplemented stub.

## Context
[ADR-0003](0003-unified-pipeline-dsl.md) committed to a single spec
language (GSL) compiling to four fixed stages — Infer, Solve, Decide,
Prove — with a Lean 4 proof certificate as "the flagship product
experience." Three later decisions, all from the same 2026-12-17 session,
each reverse or materially change a load-bearing part of that body, not
just its status line:

- [ADR-0011](0011-ocaml-as-primary-language.md): the shared IR is
  GADT-indexed (OCaml), encoding "grounded before trusted" as a type-level
  state machine (`Term[Ungrounded] -> Term[Grounded] -> Term[DecideApproved]`),
  not the host-language-agnostic IR ADR-0003 originally described.
- [ADR-0012](0012-drop-prove-lean4-stage.md): Prove/Lean4 is dropped from
  v1 entirely. There is no fourth stage, no `invariant`/`theorem` block
  kind, and no proof certificate as the flagship experience. What
  replaces it: deterministic replay and structural soundness of the rule
  set, both checked mechanically, neither requiring a prover.
- [ADR-0013](0013-reasoning-agent-pluggable-backend.md): Solve (and any
  further reasoning backend) is a pluggable, shelled-out component behind
  the typed gate, not one of a fixed set of owned engines ADR-0003
  assumed.

Per [ADR-0001](0001-record-architecture-decisions.md)'s own rule, this is
a changed mind on the core decision (how many stages, what the flagship
claim is, what the IR fundamentally is), not a partial amendment — it
gets a full superseding ADR, per [ADR-0015](0015-amended-by-status-value.md)'s
distinction between `Amended by` and `Superseded by`.

## Decision
Gantry defines a single declarative specification language (GSL) with
**three** block kinds for v1, compiled by a shared frontend
(`gantry-lang`, OCaml) into one GADT-indexed IR (`gantry-core`, ADR-0011)
before stage-specific lowering:

- `fact` / `rule` blocks → lowered to Infer-stage facts, constructible
  only as `Term[Ungrounded]` until grounded (provenance + validity
  attached, ADR-0012) into `Term[Grounded]`. A grounding failure routes to
  human review (ADR-0014), never a silent coercion.
- `constraint` / `optimize` blocks → lowered to ASP (discrete/
  combinatorial) or SMT-LIB2 (arithmetic/theory-laden), per ADR-0005's
  dispatch rule, executed by whatever reasoning backend is plugged in
  behind ADR-0013's boundary. The backend's candidate result must re-enter
  through the typed gate before anything downstream trusts it.
- `policy` / `decision` blocks (decision-table style) → lowered to the
  native Decide-stage policy engine (ADR-0006, itself superseded by
  ADR-0017 to add the structural-soundness requirement this ADR depends
  on), producing `Term[DecideApproved]` only after both the per-decision
  execution trace and the per-rule-set-version structural-soundness check
  pass.

A fourth block kind (`invariant`/`theorem`, lowering to Lean 4) is
deferred to v1.1+/v2 per ADR-0012 and is not part of v1's grammar.

The pipeline executes as a directed flow: `infer -> solve/reason ->
decide`, where each stage's output becomes part of the next stage's input
context. Stages are independently invocable (a customer can run
Infer-only, or Infer+Solve). **The v1 flagship product experience is
Infer+Decide (optionally +Solve), emitting a deterministic, replayable
decision trace — not a proof certificate.**

## Consequences
- The hard engineering problem remains the IR, but its risk profile has
  changed: it no longer needs to round-trip into Lean-suitable sorted
  first-order logic, which removes the single least-tractable lowering
  target ADR-0003 originally required. It still must round-trip losslessly
  (or with explicit, surfaced loss) between Horn-clause facts/rules, ASP/
  SMT, and decision-table logic — see `docs/spec/pipeline-spec.md` §3,
  kept current as ground truth.
- GSL is still new surface syntax customers must learn; same mitigation as
  ADR-0003 (each block kind reads like its target paradigm's idioms).
- Every pipeline run must still emit a human-readable trace showing which
  Infer facts, Solve/reasoning-backend result, and Decide rule firings
  produced the final decision — now in service of deterministic replay and
  structural-soundness review, not proof-obligation construction.
- ADR-0003 remains on disk, unedited, as historical record of the original
  four-stage bet and why it was wrong — see its own Status line pointing
  here.
