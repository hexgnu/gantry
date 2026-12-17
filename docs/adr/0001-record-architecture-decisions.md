# ADR-0001: Record Architecture Decisions

## Status
Accepted — Amended by [ADR-0015](0015-amended-by-status-value.md) (added
a 5th status value, "Amended by ADR-XXXX")

## Context
Gantry is a greenfield company and codebase. Early decisions — language choice,
pipeline shape, which symbolic engines to adopt vs. build — are expensive to
reverse once customers and example libraries depend on them. We need a durable,
versioned record of *why* a decision was made, not just what it is, so future
contributors (and future us, six months in) don't re-litigate settled questions
without new information.

## Decision
We use lightweight Architecture Decision Records (ADRs) in `docs/adr/`,
numbered sequentially, following the Michael Nygard format: Status, Context,
Decision, Consequences. Each ADR is immutable once Accepted — a changed mind
gets a new ADR that supersedes the old one, not an edit.

Status values: `Proposed`, `Accepted`, `Superseded by ADR-XXXX`,
`Amended by ADR-XXXX` (see [ADR-0015](0015-amended-by-status-value.md):
core decision stands, a later ADR added/changed a real binding
constraint), `Rejected`.

## Consequences
- Every non-trivial, hard-to-reverse technical or GTM decision gets an ADR
  before implementation starts, not after.
- ADRs are allowed to be wrong and superseded — the point is traceability,
  not permanence.
