# ADR-0024: Beachhead Vertical — Telecom Field Compliance

## Status
Accepted — Supersedes [ADR-0010](0010-beachhead-vertical-insurance.md)

## Context
[ADR-0010](0010-beachhead-vertical-insurance.md) picked insurance
underwriting/claims as v1 beachhead, backed entirely by desk research
(market sizing, NAIC regulation citations, a Blaze Advisor competitive
teardown) — zero conversations with an actual underwriter, adjuster, or
compliance officer. A multi-agent adversarial review of this repo (this
session, 2026-12-17) caught that gap directly: two different customers
were being conflated (a generic LLM-agent developer in spec 001 vs. an
insurance regulatory-compliance buyer in ADR-0010's thesis), and the
"Blaze coexistence" strategy read as "nobody would rip out their BRMS for
us" rather than a real wedge with a named buyer.

Since that review, the founder identified real, live relationships in
telecom instead of desk research: a built-in partnership customer
(Onevizion) plus design-partner conversations in progress with carriers/
vendors Lumen, Rogers, and Samsung. A separate adversarial panel (same
session) converged, independently across six reviewers, on: (a) telecom
should be the single vertical bet, not one of several, because it's the
only candidate with live market pull rather than desk research; (b) the
open question at the time was *which job* telecom's buyer is actually
hiring for — "defend me after the fact" (compliance/liability, PROVE-
shaped) or "don't let automation silently screw up" (ops-correctness,
Decide-shaped) — with no answer yet.

Later in the same session, that ambiguity resolved through direct
conversation, not desk research: the concrete decision problem is
**guiding field workers through compliance-bound installation/
maintenance work**, where the required next steps change as the worker
discovers new facts on-site (e.g. an unexpected site condition changes
what code/procedure now applies) — simultaneously an ops-correctness
problem (don't let the field tech do the wrong thing) and a compliance-
grounding problem (the thing that determines "wrong" is a code/
regulation/installation standard), resolving the earlier either/or.

**Partially resolved, same day**: real validation against Onevizion's
FieldOS product (a field-technician/coordinator platform for telecom
infrastructure inspection and closeout work) confirmed a named, measured
consequence consistent with the adversarial panel's falsification test —
see `specs/003-telecom-field-compliance/spec.md`'s Revision Note for the
generic (non-confidential) shape of what was confirmed. Gantry's role is
as an **integration layer into FieldOS** (called via the MCP surface,
ADR-0020), not a system with its own field-technician-facing UI — FieldOS
owns the checklist/evidence-capture product experience; Gantry's job is
the grounding/decision layer underneath one specific, currently-unscoped
piece of it. Confidential FieldOS/partner-specific content (compliance
document contents, defect lists, effort estimates) is deliberately not
reproduced in this repo — see the real source material, not duplicated
here, if deeper context is needed.

## Decision
Gantry's beachhead vertical is **telecom field compliance**: guiding
field technicians (installation, maintenance, inspection closeout) through
work governed by compliance/safety codes, where the applicable
requirements are re-derived as the technician discovers new on-site
facts, not fixed at job-start. Insurance (ADR-0010) is demoted to
"not pursued, record only" — not because it was proven wrong, but because
it was never validated with a real buyer and telecom is. Two other
candidate threads raised this session — legal billing review (a real
advisory relationship, structurally a strong fit for a Decide-only
pilot's data/ground-truth needs) and physical-safety inspection generally
(electrical installations, inspection closeout, treated as an anecdote
rather than a scoped vertical) — are folded into this decision rather
than left as separate open threads: physical-safety inspection *is* the
decision problem telecom field compliance names concretely, and legal
billing review remains a candidate data-access path for validating the
MVP (see [specs/003-telecom-field-compliance/spec.md](../../specs/003-telecom-field-compliance/spec.md)), not a competing
vertical.

Onevizion is the primary design-partner relationship; Lumen, Rogers, and
Samsung are in-progress conversations, not yet confirmed design partners.

## Consequences
- `docs/spec/pipeline-spec.md` §5's worked example (currently insurance
  claims routing, inherited from ADR-0010) should be replaced with a
  telecom field-compliance worked example once the MVP's concrete
  scenario is nailed down — not done by this ADR, tracked as follow-up
  work alongside the MVP scoping.
- GTM messaging shifts from "NAIC AI Model Bulletin readiness" (ADR-0010's
  hook) to whatever regulatory/safety-code framing applies to telecom
  field compliance (e.g. OSHA, NESC, carrier-specific installation
  standards) — not researched yet; do not assume NAIC-style language
  carries over.
- This is a reversible GTM decision, not a technical lock-in — same
  caveat ADR-0010 itself carried, now inherited: the pipeline
  architecture (ADR-0011–0023) is vertical-agnostic by design.
- ADR-0010 remains on disk, unedited, as historical record of the
  desk-research-only bet and why a live relationship beat it — see its
  own Status line pointing here.
