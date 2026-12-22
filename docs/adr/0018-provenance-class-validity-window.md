# ADR-0018: Fact Provenance-Class and Validity-Window Representation

## Status
Accepted

Implementation note (2026-12-21): in the shipped fact log
(`lib/factlog`), `supersedes` is not a stored field on the record — it
is derived at read time from assertion order (the previous record for
the same entity/attribute pair, by transaction order). Same observable
semantics, no denormalized pointer to keep consistent.

## Context
[ADR-0012](0012-drop-prove-lean4-stage.md) made fact freshness/provenance
tracking "required, not optional" — the finding was that a hallucinated
or stale fact could otherwise sail through grounding with nothing to stop
it, which is exactly the failure mode in the safety-critical examples
motivating this project (a "de-energized" fact true when asserted, false
when acted on). That ADR specified the requirement in prose only: an
informal enum (measured/attested/derived/LLM-extracted) and "an `asof`
distinct from assertion time." `docs/spec/pipeline-spec.md` §3 and
`specs/001-fact-grounding-log/data-model.md` now both carry a minimal
placeholder shape pending this ADR formalizing it (per the session-wide
ADR audit's Part 2 #1 finding). This ADR is that formalization.

## Decision
A `Grounded` term (ADR-0011's GADT gate) carries two records, not one
opaque "metadata" blob — they answer different questions and are checked
differently:

```
ProvenanceClass ::= Measured      // sensor/instrument reading, no inference step
                   | Attested     // a human asserted it directly (caller_identity-backed)
                   | Derived      // produced by a rule/computation over other grounded facts
                   | LlmExtracted // produced by an LLM-assisted decoder (ADR-0014) from unstructured input

Provenance  ::= { asserted_by: CallerId, asserted_at: Timestamp,
                   provenance_class: ProvenanceClass,
                   supersedes: FactId? }

Validity    ::= { asof: Timestamp,        // when the fact was true in the world
                   valid_until: Timestamp? }  // absent = no known expiry; present = hard boundary
```

**`asof` vs. `asserted_at`**: `asserted_at` is when the store learned the
fact (assignment time, per the existing Transaction concept in spec 001).
`asof` is when the fact was true in the world. These coincide for the
common case (asserting something as you learn it) and diverge for the
case that actually matters for safety (asserting "this was de-energized
as of 14:02" at 14:05, or backdating a correction). A term cannot be
constructed as `Term[Grounded]` without both.

**Staleness check — the actual enforcement mechanism**: a `Term[Grounded]`
whose `valid_until` has passed is not a type error (it was validly
grounded once) but is also not usable as an input to Decide without
re-entering grounding. Concretely: the checking function `Ground()` that produces
`Term[Grounded]` also exposes `is_current : Term[Grounded] -> Timestamp ->
Result<ProofOfCurrency, Stale>` (signature as formalized in
[ADR-0019](0019-gadt-phase-lattice.md) — a bare boolean cannot construct
the capability token this ADR requires below, so `Result<ProofOfCurrency,
Stale>` is the correct and only signature), and any reasoning-backend/
Decide-stage consumer (ADR-0013/0017) MUST call it before trusting a term
— this is a required call, not a convention, enforced by making the
Decide-stage's input-acceptance function take
`{ term; proof_of_currency: ProofOfCurrency }` where `proof_of_currency`
can only be constructed by a successful `is_current` check. A stale term that reaches
Decide without a fresh check fails the same way a malformed extraction
does: routed to human review per ADR-0014, not silently used.

**`provenance_class` is declared, not verified**: nothing in this ADR
(or in Gantry generally, per ai-engineer's session finding that "nothing
grounds the grounder") independently confirms a caller's claimed
`provenance_class` is honest. It is trusted at the same level as
`caller_identity` — a v1 scope limit, not an oversight; a provenance-class
verification layer is a credible v2 feature, not blocking v1.

## Consequences
- `specs/001-fact-grounding-log/data-model.md`'s `provenance_class`/
  `asof`/`valid_until` fields (added this session) are the concrete
  schema for this ADR's `Provenance`/`Validity` records — no further
  schema change needed there, only confirmation this ADR's semantics
  match what was already written.
- Every Decide-stage evaluation (ADR-0017) must now pass a currency check,
  not just a presence check, before treating an Infer-stage fact as
  input — this is a new, real requirement on the Decide-stage
  implementation, not just the IR.
- `provenance_class` verification (confirming a caller's declared class is
  honest, e.g. cross-checking an `Attested` claim against an actual human
  action) is explicitly out of scope for v1 and tracked as a future
  problem, not solved by this ADR.
- This ADR is a dependency of [ADR-0019](0019-gadt-phase-lattice.md) (the
  `Grounded` phase's full constructor signature) and
  [ADR-0022](0022-ruleset-versioning-deterministic-replay.md) (replay
  requires replaying against the same `Validity` state, not just the same
  values).
