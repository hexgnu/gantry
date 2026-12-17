# ADR-0012: Drop the Prove/Lean 4 Stage from v1

## Status
Proposed

## Context
[ADR-0007](0007-prove-stage-lean4.md) committed to a Lean 4 proof-obligation
pipeline as Gantry's differentiator over "LLM + guardrails": a third-party-
checkable certificate that a decision complied with stated invariants.

A multi-agent adversarial review of this repo's concept and specs (session
of 2026-12-17) converged on this specifically being the weakest, least-
buildable, least-wanted part of the architecture, from four independent
angles:

1. **The certificate can be vacuous.** This repo's own worked example in
   `docs/spec/pipeline-spec.md` §3 is provable by inspecting the Decide
   table alone — it needs no prover. ADR-0007's own graceful-degradation
   policy ("decision made, proof obligation pending/unresolved" rather than
   blocking) creates direct selection pressure for authors to weaken
   invariants until they auto-discharge, since nothing in the architecture
   distinguishes a deep theorem from a restatement of the table it
   certifies. The product metric "% obligations discharged" can rise
   purely because certificates get more vacuous, not more meaningful.
2. **It proves the wrong thing.** Per `Obligation ::=
   Prove(Proposition, Context: Fact*, Decision: DecideResult)`, the
   premises (`Context`) are admitted to Lean's kernel as axioms. Lean's
   kernel guarantees the proposition follows from the context; it says
   nothing about whether the context is *true*. A hallucinated or stale
   fact from Infer produces a proof term exactly as valid, and exactly as
   third-party-checkable, as a correct one. The IR as specified has no
   representation of fact *freshness* (no `asof`, no TTL, no provenance
   class on a term) — which is precisely the failure mode in the
   safety-critical examples motivating this whole project (a
   "de-energized" fact that was true when asserted, false when acted on).
   The proof layer is strongest exactly where the risk isn't, and silent
   exactly where it is.
3. **It can make things worse, not better.** A green certificate shifts a
   human reviewer from checking the answer to checking the badge —
   automation bias, with a more authoritative-looking badge than a plain
   LLM answer would have carried. Laundering a wrong answer into something
   that *looks* more trustworthy than "no answer" is a worse outcome than
   shipping without the proof layer at all.
4. **It targets the stage with no uncertainty and ignores the one with
   all of it.** Decide, as specified (ADR-0006), is a deterministic
   decision table with a mandatory execution trace — given its facts and
   its table, the decision is already its own proof. Certifying it in Lean
   proves either a tautology or that the evaluator implements hit-policy
   semantics correctly, which is a differential-testing problem against a
   reference implementation, not a theorem-proving problem. Meanwhile nothing
   in the architecture independently re-verifies Infer's fact extraction,
   which is where real disputes (was that fact true, was that rule even
   applicable) actually live.
5. **It is also the least buildable piece**, independent of whether it's
   worth building: automatic, correct proof-obligation generation from
   spec IR is closer to an open research problem than a bounded
   engineering task, with no clear completion criterion — the opposite of
   Infer/Decide/Solve, which are each hard but bounded.

"Third-party checkable without trusting Gantry's runtime" (ADR-0007's core
claim) also doesn't hold as specified: the auditor still has to trust the
unverified GSL-to-Lean translation layer and the claim that the encoded
invariant actually matches the regulation in force. Three of four trust
dependencies sit outside Lean's kernel; the real trusted base is Gantry's
own compiler, not Lean's.

## Decision
The Prove stage, and Lean 4 as a dependency, is dropped from v1 entirely.
ADR-0007 is superseded, not amended — this is not "defer the hard part,"
it is "this mechanism doesn't deliver the claim it was meant to deliver,
as specified."

What replaces it: "grounded and provable," as a v1 claim, narrows to two
things Gantry can actually deliver and check mechanically:
- **Deterministic replay**: facts stored with provenance and an `asof`
  validity window (closing the gap identified in finding 2 above — this
  is now a required IR change, not optional), a versioned rule set, and
  bit-identical re-execution against historical input. This is the actual
  differentiator a plain LLM-plus-eval-harness cannot offer at any price,
  and it needs no prover.
- **Structural soundness of the rule set itself**, not of each decision:
  exhaustiveness, non-overlap, and non-contradiction of the Decide-stage
  decision table, checked as a SAT/SMT query against the table once per
  version, not once per decision. This reuses the Solve-stage boundary
  (ADR-0005/ADR-0013) rather than requiring a new subsystem, and the cost
  amortizes across every decision made under that rule version.

A future Prove/Lean4 stage is not ruled out permanently — it becomes a
v1.1+/v2 question, revisited only if a design partner explicitly refuses
to sign off without a formal proof artifact specifically (not "wants more
assurance," which the two mechanisms above already address), and only
with the fact-freshness and premise-fidelity gaps above closed first.

## Consequences
- `gantry-prove` (or its OCaml equivalent) is removed from the v1 crate/
  library plan. No Lean 4 hiring need for v1.
- The IR (`gantry-core`) must represent fact validity windows and
  provenance class (measured / attested / derived / LLM-extracted) as
  first-class, not metadata — this is now required for Infer, not
  optional, and is a direct input to [ADR-0011](0011-ocaml-as-primary-language.md)'s
  GADT-indexed grounding gate.
- The GTM claim shifts from "machine-checked proof certificate" to
  "deterministic, replayable, structurally-sound decision trail" — a
  smaller, honest claim, not a weaker product: it's the thing this
  session's panel confirmed a telecom/ops buyer would actually recognize
  as solving their stated problem (traceability), versus a proof artifact
  nobody asked for.
- `docs/spec/pipeline-spec.md` and the worked example must be revised to
  remove the Prove stage and its invariant/theorem block kind, or
  explicitly mark them as deferred/v2.
