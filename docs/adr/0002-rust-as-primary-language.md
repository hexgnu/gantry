# ADR-0002: Rust as the Primary Implementation Language

## Status
Superseded by [ADR-0011](0011-ocaml-as-primary-language.md)

## Context
Gantry's core engine sits in the hot path between an LLM/agent and a
regulated business decision: it has to run low-latency symbolic reasoning
(fact derivation, constraint solving, policy evaluation, proof checking)
inline with inference calls, often co-located with LLM runtimes that are
themselves increasingly native/systems code (llama.cpp, candle, ONNX
Runtime, TensorRT-LLM, vLLM's C++ core).

The product being pitched to regulated-industry buyers is, itself, a
correctness-and-auditability story. The implementation substrate should not
undercut that pitch with a GC-paused, type-unsafe, or hard-to-audit runtime.

The symbolic-AI ecosystem we're integrating is split across languages:
- Drools / IBM ODM / Pega-style BRMS: JVM.
- Clingo (ASP): C/C++ core (`libclingo`), with a C API.
- Z3 / cvc5 (SMT): C/C++ core with C APIs; both have mature Rust bindings.
- Lean 4: compiles to C, exposes a C FFI; the language itself is not Rust.

So no single existing runtime (JVM, Python, etc.) is a native host for all
four stages — everything is an FFI boundary from *some* host language.
Given that, the choice is about the best host for *orchestrating* C ABIs
and owning the custom pieces we have to build ourselves (the IR, the
Infer-stage Datalog/RETE engine, the Decide-stage policy engine).

Alternatives considered:
- **JVM (stay close to Drools)**: gets Drools for free, but inherits GC
  pause unpredictability, a heavier deployment footprint, and weaker
  low-level FFI ergonomics for Clingo/Z3/Lean's C ABIs. Also undercuts the
  "built for provable, inspectable correctness" positioning with a stack
  that is itself large and hard to fully audit.
- **Python**: best ML/LLM ecosystem glue, but GIL and performance issues
  make it a poor host for a RETE/Datalog engine processing a continuous
  fact stream, and a poor citizen for safety-critical infra claims.
- **Go**: easier FFI story than Python, GC like JVM but lighter; weaker
  story for the mathematically dense Solve/Prove stages (fewer FFI-friendly
  numeric/logic libraries, immature SMT/ASP bindings).
- **OCaml/Haskell**: excellent fit for the IR/compiler and theorem-proving
  adjacency (Lean and Coq are themselves ML-family influenced), but worse
  talent pool, worse FFI/deployment ergonomics for a commercial product,
  and worse integration with the LLM-runtime ecosystem we have to sit next
  to in production.

## Decision
Rust is the primary implementation language for the Gantry core engine: the
shared IR, the compiler/frontend (`gantry-lang`), the Infer stage, the
Decide stage, and the orchestration layer that drives the Solve stage
(Clingo/Z3/cvc5 via FFI) and the Prove stage (Lean 4 via FFI/subprocess).

Non-Rust components remain non-Rust where it's the correct tool:
- Lean 4 proof scripts/tactics are written in Lean, not transpiled to Rust.
- Customer-facing policy/spec authoring uses the Gantry DSL (ADR-0003),
  which compiles to Rust-hosted IR, not Rust source.

## Consequences
- We give up "just use Drools" — the Decide stage is a from-scratch build
  (ADR-0006), not a wrapped JVM dependency. This is real cost, paid
  deliberately for deployment simplicity and audit-story coherence.
- Rust's symbolic-AI library ecosystem is immature (no mature native RETE,
  no first-class maintained Clingo bindings). We will be authoring and
  maintaining FFI bindings ourselves; budget for this as core-team work,
  not a quick `cargo add`.
- We get memory safety, predictable latency, and a single static binary
  deployment story, which materially helps the compliance/audit sales
  motion and simplifies on-prem/air-gapped deployment for regulated
  customers who require it.
