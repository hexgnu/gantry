# ADR-0013: Reasoning Backend Is Pluggable Behind the Typed Grounding Gate

## Status
Accepted

Implementation note (2026-12-21): the boundary is implemented as
[ADR-0023](0023-reasoning-backend-wire-contract.md)'s envelope in
`lib/reasoning_backend` — Clingo is the working v1 backend, Z3 is
enum-reserved (explicit `backend_error`, not a fake adapter). The
re-entry rule this ADR demands is enforced structurally: requests take
facts only via `Core.current_fact` (grounded + currency-checked), and
solver output comes back as plain ungrounded candidate atoms that only
`Core.ground`/`Core.is_current` can turn back into trusted facts.

## Context
With Prove/Lean4 dropped ([ADR-0012](0012-drop-prove-lean4-stage.md)),
Gantry's remaining differentiation question is no longer "how do we
mathematically certify a decision" but "how do we guarantee that whatever
does the actual reasoning — constraint solving, further inference, or
decisioning beyond the deterministic table — only ever acts on facts that
are grounded, fresh, and provenance-tracked."

That question has a different answer than the original ADR-0003/ADR-0005
framing assumed. ADR-0003 treated Infer, Solve, Decide as a fixed pipeline
of from-scratch or tightly-bound engines. [ADR-0011](0011-ocaml-as-primary-language.md)'s
GADT-indexed grounding gate makes a different structure possible: the
*type system*, not the specific engine behind it, is what enforces
"grounded before trusted." That decouples two questions that were
previously bundled — (1) what grounds and gates facts (always Gantry's own
typed core, not negotiable), and (2) what actually reasons over them once
grounded (Clingo today, an LLM-based agent tomorrow, swappable, because
its output has to re-enter through the same gate regardless).

This also directly answers the risk this session's adversarial review
raised about an LLM-based reasoning path reintroducing the exact
"black-box, vibed" problem Gantry exists to solve: an LLM reasoning over
verified facts can still apply the wrong rule to them, and nothing catches
that unless the Decide-stage structural checks (non-overlap, non-gap,
non-contradiction — see ADR-0012) still gate its output before anything
downstream acts on it. Swapping the reasoning backend must not be allowed
to make that gate optional.

## Decision
Define a reasoning-backend boundary with one contract: it receives
`grounded term`s (GADT-indexed, per ADR-0011) and must return a candidate
result that re-enters through the same typed gate — constructible as
`decide_approved` only by passing the Decide-stage's structural checks —
before anything downstream trusts it. What sits behind that boundary is
an implementation choice, not an architecture commitment, and is expected
to change per deployment:
- **v1 default**: Clingo (ASP) for discrete/combinatorial choice, shelled
  out to per ADR-0005, with Z3 added only when a concrete workload
  demonstrates Clingo-alone is insufficient (ADR-0005's existing
  deferral policy for cvc5/SMT stands, extended to apply to the whole
  Solve boundary, not just cvc5).
- **Future/pluggable**: an LLM-based reasoning agent, invoked the same way
  (out-of-process, typed-gate-checked output), for reasoning shapes a
  symbolic solver doesn't cover well. This is not built in v1; this ADR
  exists so that when it is, it is additive to the gate, not a bypass of
  it.

Building from-scratch reasoning engines (the original from-scratch
Datalog/RETE commitment in ADR-0004, in particular) is deprioritized in
favor of this shell-out-behind-a-gate structure wherever a mature existing
tool covers the need — ADR-0004 should be revisited against existing
incremental-Datalog-with-provenance options (e.g. Soufflé, CozoDB) before
committing to a from-scratch build, consistent with this session's
technical review finding that RETE-from-scratch is the highest-risk,
least-differentiated engineering bet in the original plan.

## Consequences
- The typed gate (ADR-0011) becomes the actual trust boundary and product
  claim, not any specific reasoning engine. "Which solver" and "symbolic
  vs. LLM reasoning" become deployment/configuration decisions, not
  architecture bets made once and locked in.
- `gantry-infer`'s scope narrows to grounding (unstructured input → typed,
  provenance-tracked, freshness-tracked facts) rather than also owning
  general-purpose incremental derivation — derivation becomes something
  the reasoning backend does, gated on the way back in, not something
  Gantry necessarily builds from scratch.
- This requires the Decide-stage structural checks from ADR-0012
  (exhaustiveness, non-overlap, non-contradiction) to be mandatory and
  always-on for any reasoning backend's output, not an optional add-on —
  this is the one piece of the original architecture this ADR treats as
  non-negotiable regardless of what's plugged in behind the shell-out.
- ADR-0004 (Infer stage, from-scratch Datalog/RETE) should be revisited
  before build start, not treated as settled by this ADR.
