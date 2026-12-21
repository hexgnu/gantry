# ADR-0014: Type-Check Failure Is the Human-in-the-Loop Trigger

## Status
Proposed

## Context
[ADR-0011](0011-ocaml-as-primary-language.md)'s GADT-indexed gate rejects
a term that doesn't type-check at the required phase (`ungrounded ->
grounded -> decide_approved`), but rejection alone isn't a complete
mechanism — it says what doesn't get trusted, not what happens next. This
session's technical review (ai-engineer) named the actual gap precisely:
whatever extracts typed facts out of unstructured input (a "decoder,"
likely LLM-assisted) is itself unverified, and nothing in ADR-0011/0013 as
written grounds *that* step. Meanwhile, one of this session's standing
"12 favorite problems" — honest degradation: when the system isn't
confident, is "I don't know, escalate" a real path, or does it default to
a fluent guess? — had no concrete enforcement mechanism, only a stated
intent. ADR-0012 separately documented the failure mode of leaving
degradation as a policy convention: ADR-0007's old "gracefully degrade to
unresolved" rule created selection pressure for authors to weaken
invariants until they passed, because nothing forced the failure to stay
visible.

## Decision
A failure to construct a term at the required GADT phase — a missing
required field, an enum value outside the declared set, two facts that
can't resolve to one `grounded` term, a decoder output that doesn't match
any constructor in the target type — is never silently retried until it
parses, never passed through on a best-effort guess, and never discarded.
It is surfaced as a structured human-review item carrying the same
information a compiler error gives a developer: what was attempted, which
constructor/field/clause it failed against, and why.

This makes honest degradation a type-system-enforced default rather than
a convention the extraction/decoder code has to remember to implement —
the reviewer sees exactly where grounding broke down, not a vague "low
confidence" flag. It is also the inverse of the failure mode ADR-0012
identified in the old Prove stage: visibility increases on failure here,
it does not get quietly smoothed over.

This does not fully resolve ai-engineer's decoder-gap finding — the
decoder's *successful* outputs are still only as trustworthy as the
decoder itself, and a decoder that's wrong but produces well-typed output
still passes the gate. What this ADR closes is narrower and still real:
the decoder's *failures* can no longer disappear silently. Decoder
trustworthiness on the success path remains an open problem, to be
addressed by provenance-class tracking (ADR-0012) and whatever benchmark
work (spec 002, extended per ai-engineer's recommendation to benchmark
against MiniCheck/AlignScore/FActScore) validates it empirically.

**Update, 2026-12-21 cross-spec consistency review**: the success-path gap
above is now partially closed, not just named. `specs/001-fact-grounding-log`
adds a source-span requirement (its contracts/mcp-tools.md): an
`llm_extracted` fact must carry a verbatim quote from the source text that
supports the asserted value, and the quote's presence/support is checked
mechanically before the fact is accepted — catching "well-typed but wrong
value" (the highest-consequence failure mode: right shape, fabricated
number) without a second model. This still doesn't fully resolve the gap
(a hallucinated quote that happens to also appear verbatim in the source
text, out of context, would pass) but it is a real, cheap, deterministic
check where none existed before.

## Consequences
- The extraction/decoder layer must be built to fail loudly and
  specifically at the type boundary, not to coerce ambiguous input into
  the nearest-fitting constructor — this is a design constraint on
  `gantry-lang`/`gantry-infer`, not just an IR property.
- Every human-review item generated this way needs its own provenance
  record (what was attempted, when, by what decoder version) — this
  reuses, rather than duplicates, the provenance/freshness tracking
  ADR-0012 already made required.
- A review queue is now a required v1 product surface, not a nice-to-have:
  there must be a place a human sees and resolves these flagged items,
  and that resolution itself becomes a new fact with its own provenance
  (a human-asserted grounding, same shape as any other).
- This does not replace adversarial/benchmark evaluation of the decoder's
  success path (ADR-0013, spec 002) — it only guarantees failures are
  visible, not that successes are correct.
- **Review-queue severity axis (added 2026-12-21)**: not every decode
  failure belongs in the human-review queue at the same weight. A
  *transport*-level defect (markdown-wrapped JSON, a reasoning model's
  `<think>` preamble, trailing prose around otherwise-valid JSON) is a
  formatting problem the decode layer should eliminate deterministically
  — via grammar/JSON-schema-constrained generation (e.g. a `format`
  parameter, GBNF) — logged, not queued. A *content*-level defect (an
  attribute outside the schema, FR-012 in spec 001; an unparseable value;
  a source-span that doesn't support the claimed value, see the Update
  above) is what the review queue exists for. Conflating the two means
  the queue fills with formatting noise and the real, decision-relevant
  failures get buried in it — "fail loudly" and "usable queue" are in
  direct tension without this distinction, and this ADR's original
  Decision was silent on it.
