# ADR-0003: Unified Specification Language Compiling to Infer/Solve/Decide/Prove

## Status
Superseded by [ADR-0016](0016-unified-pipeline-dsl-v2.md)

## Context
The four symbolic paradigms we want to offer — forward-chaining/Datalog
inference, ASP/SMT constraint solving, rule/policy decisioning, and
machine-checked proof — each have their own mature, independent surface
languages (Drools DRL, Clingo's ASP dialect, SMT-LIB2, Lean 4 tactic/term
syntax). Asking a customer's compliance/risk team to author policy in four
different languages, and to manually keep the translations between them
consistent, defeats the point of "grounding" — the seams between stages
become exactly where silent drift and ungrounded claims creep back in.

We also need the stages to compose as a *pipeline*, not four disconnected
tools: facts asserted or derived in Infer must flow into Solve's constraint
model, Solve's result must flow into Decide's policy evaluation, and
Decide's decision + the policy it satisfied must flow into Prove as a
proof obligation. That data flow only stays coherent if there's one typed
representation underneath all four surface syntaxes.

## Decision
Gantry defines a single declarative specification language (working name:
**GSL**, Gantry Specification Language) with four block kinds, compiled by
a shared frontend (`gantry-lang`) into one typed intermediate
representation (the **Fact/Term IR**, ADR-0004) before stage-specific
lowering:

- `fact` / `rule` blocks → lowered to Infer-stage Datalog/RETE programs.
- `constraint` / `optimize` blocks → lowered to ASP (discrete/combinatorial)
  or SMT-LIB2 (arithmetic/theory-laden), chosen per ADR-0005's dispatch
  rule.
- `policy` / `decision` blocks (decision-table style) → lowered to the
  native Decide-stage policy engine (ADR-0006).
- `invariant` / `theorem` blocks → lowered to Lean 4 propositions and proof
  obligations (ADR-0007).

The pipeline executes as a directed flow: `infer → solve → decide → prove`,
where each stage's output (a fact set, a model/assignment, a decision +
justification trace) becomes part of the next stage's input context. Stages
are independently invocable (a customer can run just Infer, or Infer+Solve)
but the flagship product experience is the full pipeline with an emitted
proof certificate at the end.

## Consequences
- The hard engineering problem this creates is the IR: it must be expressive
  enough to round-trip into Horn-clause-like facts/rules (Infer), ASP
  programs with choice/preference (Solve), decision-table policy logic
  (Decide), and sorted first-order logic suitable for Lean elaboration
  (Prove) — without silent loss of meaning at any lowering step. This is
  the single riskiest technical bet in the architecture and needs its own
  spec (`docs/spec/pipeline-spec.md`) kept current as ground truth.
- GSL is new surface syntax customers must learn. We mitigate this by
  keeping each block kind close to its target paradigm's idioms (so a
  `policy` block reads like a decision table, not like Datalog) rather than
  inventing a fully novel notation.
- Because translation is lossy-risk by construction, every pipeline run
  that reaches the Prove stage must emit a human-readable trace showing
  which Infer facts, Solve model, and Decide rule firings the final proof
  obligation was built from — not just the proof result. This is a product
  requirement, not just a debugging nicety, given the audit use case.
