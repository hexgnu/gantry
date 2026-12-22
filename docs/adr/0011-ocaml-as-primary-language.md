# ADR-0011: OCaml as the Primary Implementation Language

## Status
Accepted — Amended by [ADR-0019](0019-gadt-phase-lattice.md) (the phase
lattice is four phases, not the three sketched here)

## Context
[ADR-0002](0002-rust-as-primary-language.md) chose Rust, reasoning that (a)
Gantry would be co-located with increasingly native LLM runtimes
(llama.cpp, candle, vLLM's C++ core) and shouldn't undercut its own
correctness pitch with a GC'd runtime, and (b) Rust was the best available
host for orchestrating the C ABIs of Clingo, Z3/cvc5, and Lean 4.

Two things have changed since that decision, and neither required new
research — both were already visible in this repo's own specs:

1. **The co-location premise doesn't hold.** [Spec
   001](../../specs/001-fact-grounding-log/spec.md) defines Gantry's actual
   integration surface as an MCP tool server: an agent calls `assert_fact`
   / `query` as a tool, out-of-process, over a protocol. Gantry is not
   statically linked into an LLM inference runtime. The GC-pause-next-to-
   native-inference argument in ADR-0002 was weaker than it looked even at
   the time it was written.
2. **No code has been written against the Rust decision.** All six crates
   under `crates/` are doc-comment stubs (ADR check: zero non-comment lines
   as of this ADR). Reversing ADR-0002 costs a Cargo-to-dune repo
   conversion, not a rewrite.

What's still true from ADR-0002, and this ADR does not dispute:
- Rust's C FFI tooling (`bindgen`, the existing Clingo/Z3/cvc5 crates) is
  more turnkey than OCaml's `ctypes`/hand-rolled stubs. Binding Clingo and
  Z3 from OCaml is real, uncompensated work.
- Rust has a larger hiring pool than OCaml. If/when Gantry hires beyond its
  founder, this is a real cost, paid deliberately.

What's new in favor of OCaml, and this is the actual reason, not a
secondary one — **GADTs let the shared IR encode grounding as a type-level
state machine, not a runtime convention.** The risk a from-scratch Lean4
proof layer turned out not to close (see [ADR-0012](0012-drop-prove-lean4-stage.md))
is garbage-in-proof-out: nothing stopped an ungrounded or stale fact from
reaching a stage that trusted it. A GADT-indexed IR can make that
structurally impossible rather than procedurally checked:

```
type ungrounded
type grounded
type decide_approved

type _ term =
  | Extracted : raw_input -> ungrounded term
  | Grounded  : ungrounded term * provenance * asof -> grounded term
  | Approved  : grounded term * decide_trace -> decide_approved term
```

A function that only accepts `decide_approved term` cannot be called with
an `ungrounded term` — not "shouldn't," cannot, at compile time, regardless
of which reasoning backend (symbolic solver or LLM agent, see
[ADR-0013](0013-reasoning-agent-pluggable-backend.md)) produced the
candidate value. Rust's type system can approximate this with phantom
types and sealed traits, but OCaml's exhaustiveness-checked pattern
matching over GADT constructors is where this pattern is idiomatic, not
bolted on. This is the actual engineering payoff of the language switch —
everything else below is secondary.

Supporting, secondary reasons:
- Four of five owned stages (`core`, `lang`, `infer`, `decide`) are also
  compiler/type-checker-shaped problems generally: parsing a spec language,
  lowering one IR to several typed targets, pattern-matching over decision
  tables. OCaml's home turf independent of the GADT argument above.
- The Prove/Lean4 stage is dropped from v1 per ADR-0012, which removes what
  was previously the strongest *language-specific* argument for staying
  close to Lean's own ML-family tooling — the GADT-grounding-gate argument
  above does not depend on Prove existing at all, and is the reason this
  ADR still holds without it.

## Decision
OCaml is the primary implementation language for `gantry-core` (the
GADT-indexed grounding-gate IR) and `gantry-lang`, and for the Infer and
Decide stages that produce/consume terms at specific gate phases.

Solve, and any further reasoning/inference backend reached by shelling out
per ADR-0013, is an explicit, deliberate exception, not an oversight:
Clingo (ASP) and Z3/cvc5 (SMT) are both C-ABI libraries with mature Rust
bindings and, at best, second-class OCaml bindings. These stay boundary
components — implemented either as a small Rust helper the OCaml core
drives over a process/IPC boundary, or as direct subprocess invocation of
the `clingo` / `z3` CLIs, or an out-of-process LLM-based reasoning agent —
decided when that stage is actually built, not speculatively now. Either
way, the reasoning backend's output must re-enter through the typed gate
(cannot be constructed as a `grounded`/`decide_approved` term except by
the checking functions) before anything downstream trusts it.

## Consequences
- `Cargo.toml` and `crates/` are replaced by a `dune-project` and a dune
  workspace, structure to be specified in its own ADR when the conversion
  is actually carried out. No source is lost in the conversion — the
  existing crates contain no logic, only doc comments describing what each
  stage must do.
- We take on hand-rolled or community `ctypes` bindings for whichever
  Solve-stage integration path is chosen later. This is real, budgeted
  work, same category of cost ADR-0002 already flagged for Rust's Clingo
  bindings — it moves, it doesn't disappear.
- If Gantry hires beyond its founder, OCaml's smaller hiring pool is a real
  constraint ADR-0002 correctly identified; this ADR accepts that cost in
  exchange for GADT-typed IR and compiler-shaped ergonomics across four of
  five stages.
- This is a pre-implementation reversal, not a migration: it is being made
  explicitly because it is still cheap, and would not be revisited lightly
  once real OCaml code exists.
