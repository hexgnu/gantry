# ADR-0005: Solve Stage — Dual Backend, ASP (Clingo) for Combinatorial Choice, SMT (Z3 + cvc5) for Theory-Laden Constraints

## Status
Proposed — Amended by [ADR-0013](0013-reasoning-agent-pluggable-backend.md)
(Solve is a pluggable, shelled-out boundary behind the typed grounding
gate, not a from-scratch-build commitment; cvc5 deferral policy extended
to the whole Solve boundary) and by
[ADR-0023](0023-reasoning-backend-wire-contract.md), which specifically
reverses this ADR's "we will need to author and maintain Rust FFI
bindings to `libclingo` ourselves" sub-decision (see Decision below) in
favor of subprocess CLI invocation (`clingo --outf=2`, `z3 -in`) — no FFI
bindings are built. The ASP-vs-SMT dispatch semantics below (which this
ADR's actual core decision is) are unaffected by either amendment; only
the binding mechanism changed, twice.

## Context
"Solve" problems arising from regulated-decision use cases split into two
families that neither ASP nor SMT alone covers well:

- **Discrete combinatorial choice with preferences/defaults** — e.g.
  "assign this claim to an adjuster, respecting caseload and licensing
  constraints, preferring the adjuster with the relevant specialty" or
  "find a treatment plan consistent with formulary and prior-auth rules."
  This is ASP's home turf: stable-model semantics, choice rules, weak
  constraints for optimization/preference.
- **Theory-rich arithmetic/bounds/real-world-fact checking** — e.g. "is
  this loan's APR within regulatory bounds given these computed cash
  flows" or "does this clinical dosage calculation satisfy the safety
  envelope." This is SMT's home turf: linear/nonlinear arithmetic,
  bitvectors, arrays, uninterpreted functions with decision procedures.

Forcing one paradigm to simulate the other is possible (ASP can encode
bounded arithmetic awkwardly; SMT can encode small discrete choice via
boolean/enum encodings) but produces worse solve times and worse
counterexample/explanation quality than using the native tool, and
explanation quality matters directly for the audit use case.

## Language note (added post-ADR-0011/ADR-0013)
"We will need to author and maintain Rust FFI bindings to `libclingo`
ourselves" below predates [ADR-0011](0011-ocaml-as-primary-language.md)
(OCaml core) and [ADR-0013](0013-reasoning-agent-pluggable-backend.md)
(Solve is a pluggable, shelled-out boundary behind the typed gate, not a
language-specific build commitment). In practice this means either an
OCaml `ctypes` binding to `libclingo`/`z3`, a small Rust helper process
the OCaml core drives over IPC, or direct subprocess invocation of the
`clingo`/`z3` CLIs — ADR-0013 defers which, to be decided when this stage
is actually built. The ASP/SMT dispatch semantics below are unaffected by
the language/binding choice.

## Decision
Solve stage ships two backends:
- **ASP via Clingo** (`libclingo`, C API, MIT licensed) for
  `constraint`/`optimize` blocks that compile to finite-domain
  choice/optimization programs.
- **SMT via Z3** (MIT licensed, mature `z3` Rust crate) as the default SMT
  backend, with **cvc5** (BSD licensed) as a secondary backend for
  theories/performance profiles where it outperforms Z3 (notably strings
  and some nonlinear arithmetic), selectable per-query.

The compiler (`gantry-lang`) performs dispatch at lowering time: constraint
blocks over finite/discrete domains with explicit choice/preference syntax
lower to ASP; blocks with arithmetic/real/theory expressions lower to
SMT-LIB2. Explicit backend hints in GSL override the default dispatch for
cases the heuristic gets wrong.

We will need to author and maintain Rust FFI bindings to `libclingo`
ourselves — existing community crates are thin/unmaintained as of this
writing and should be re-evaluated, not assumed usable, before the Solve
stage build starts.

## Consequences
- Two solver backends means two sets of failure modes, two explanation/
  counterexample formats to normalize into one audit-trace representation,
  and two dependencies to vendor/license-track (confirmed compatible:
  Clingo MIT, Z3 MIT, cvc5 BSD — all permit commercial redistribution).
- The ASP/SMT dispatch heuristic is a known source of surprising behavior
  for users; the explicit-hint escape hatch is mandatory at v0, not a
  nice-to-have.
- cvc5 as a secondary backend is deferred until a concrete customer
  workload demonstrates Z3 is insufficient — avoid building it speculatively.
