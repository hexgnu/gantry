# ADR-0007: Prove Stage — Lean 4 as the Trusted Proof Kernel

## Status
Superseded by [ADR-0012](0012-drop-prove-lean4-stage.md)

## Context
The entire differentiation thesis of Gantry versus "LLM + guardrails" or
"LLM + RAG" competitors is that a decision can ship with an artifact a
*third party* (auditor, regulator, opposing counsel) can independently
check, without trusting Gantry's runtime or the LLM that produced the
initial claims. That requires a small, trusted proof-checking kernel —
exactly what interactive theorem provers (Lean, Coq, Isabelle) are for —
rather than "we ran our verifier and it said yes."

Lean 4 specifically: small trusted kernel, an active and fast-growing
automation ecosystem (`Lean Copilot`, `DeepSeek-Prover`, `LeanDojo`-style
tooling) that can auto-discharge a meaningful fraction of routine proof
obligations rather than requiring hand-written proofs per decision, a
2023-2025 wave of LLM-for-theorem-proving research/products to draw talent
and technique from, and prior art for exactly this "LLM proposes, Lean
checks" pattern (closest comparable: Harmonic AI; see competitive
landscape research). Coq/Isabelle are credible alternatives but have
smaller momentum in the specific "LLM-assisted automation" niche we need
for proof obligations to be tractable at product scale rather than
requiring a human prover for every decision.

Lean 4 is not Rust — it compiles to C and exposes a C ABI, but proof
scripts/tactics are Lean code, and the proof-checking kernel is Lean's own
runtime, not something we reimplement in Rust (reimplementing a proof
kernel would itself undermine the "trusted kernel" premise).

## Decision
Prove stage translates Decide-stage decisions + the GSL `invariant`/
`theorem` obligations they must satisfy into Lean 4 propositions, and
attempts to discharge them via a tactic library plus automation (starting
with off-the-shelf tactics and `Lean Copilot`-style assistance; evaluate
`DeepSeek-Prover`-style model-driven proof search for obligations the
tactic library can't close). Arithmetic-heavy sub-goals route back through
the Solve stage's SMT backend (Z3) as a decision procedure, bridged into
Lean via existing Lean-SMT bridges.

Integration is via **subprocess** invocation of `lake`/`lean` at v0 (invoke
Lean as an external process, pass the proof obligation, parse the
pass/fail + certificate), not in-process FFI embedding. In-process
embedding via Lean's C ABI is deferred until subprocess latency is shown
to be a real product constraint.

## Consequences
- Not every obligation will auto-discharge; the product must gracefully
  degrade to "decision made, proof obligation pending/unresolved" rather
  than blocking the pipeline, with that status itself visible in the audit
  trace — an honest "we couldn't prove this" is strictly better for the
  trust story than silently skipping the Prove stage.
- Subprocess integration adds latency (process spawn, serialization) that
  in-process FFI would avoid; acceptable at v0 because Prove-stage calls
  are expected to be less latency-sensitive than Infer/Solve (compliance
  sign-off, not real-time agent loop), revisit if that assumption breaks.
- Talent implication: the team needs genuine Lean 4 / interactive theorem
  proving expertise, not just "can write Rust." This is a hiring
  constraint, not just a technical one.
