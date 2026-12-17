# ADR-0006: Decide Stage — Native DMN-Inspired Policy/Decision Engine

## Status
Superseded by [ADR-0017](0017-decide-stage-v2-structural-soundness.md)

## Context
The Decide stage is where business/compliance policy logic lives — the
layer a risk officer or compliance team actually reads and signs off on
(e.g. "if claim amount exceeds $X and prior denial reason is in {set},
route to manual review"). Given ADR-0002 (Rust, not JVM), Drools itself is
not embeddable here. We need either a from-scratch rule syntax or an
existing standard to anchor on.

[Decision Model and Notation (DMN)](https://www.omg.org/spec/DMN/) is an
OMG standard purpose-built for exactly this: decision tables, hit policies
(first-match, unique, priority, collect), and a defined expression
language (FEEL), already used inside Pega/IBM ODM-adjacent tooling and
familiar to business-rules and compliance audiences in regulated
industries. Reusing its *semantics* (decision tables + hit policies) gives
us a well-understood, standards-grounded model instead of an invented one,
without requiring us to adopt DMN's verbose XML interchange format as our
authoring syntax.

## Decision
Build a native Rust decision-table engine implementing DMN's core
semantics (decision tables, standard hit policies: Unique, First, Priority,
Collect) as the execution model for GSL's `policy`/`decision` blocks,
authored in GSL's own concrete syntax rather than DMN XML. The engine
consumes Infer-stage facts and Solve-stage results as its evaluation
context and must produce, for every decision, a full execution trace: which
rows/rules fired, in what order, against what input values — not just the
output. This trace is both a UX requirement (explainability to a human
compliance reviewer) and a build input to the Prove stage's proof
obligation.

We do not adopt DMN's FEEL expression language verbatim; GSL's own
expression syntax is used inside decision-table cells, kept close to FEEL
semantics where there's no reason to diverge.

## Consequences
- This is a from-scratch build, same cost profile as the Infer stage, but
  smaller in scope — decision tables + hit policies are a well-bounded
  problem compared to general incremental Datalog evaluation.
- Picking DMN semantics (vs. inventing our own) buys faster trust with
  compliance-side buyers who may already know DMN from Pega/IBM tooling,
  and gives us a credible answer to "is this standards-based?" in sales
  conversations.
- Full execution traces are mandatory output, not optional telemetry —
  treat trace completeness as a correctness requirement with test coverage,
  not a logging afterthought.
