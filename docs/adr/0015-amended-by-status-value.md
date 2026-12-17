# ADR-0015: Add "Amended by ADR-XXXX" as a Status Value

## Status
Accepted

## Context
[ADR-0001](0001-record-architecture-decisions.md) defines a closed,
4-value Status vocabulary (`Proposed`, `Accepted`, `Superseded by
ADR-XXXX`, `Rejected`) and states that a changed mind gets a new ADR, not
an edit. During a single rapid-iteration session (2026-12-17), ADR-0003,
ADR-0004, and ADR-0005 were each given ad-hoc, non-standard status
annotations ("amended by ADR-0013," "flagged for revisit by ADR-0013")
because the actual situation in each case didn't fit either remaining
option cleanly: the ADR wasn't fully superseded (its core decision still
stood) but it also wasn't untouched (a real, binding change had been made
to part of it). Forcing either label misrepresents the document: calling
it "Superseded" when 80% of the body still governs is misleading; leaving
it bare `Proposed` when a later ADR has materially changed what it means
hides a real dependency.

A full-supersession rewrite is the right tool when an ADR's core decision
reverses (see ADR-0016 superseding ADR-0003, ADR-0017 superseding
ADR-0006 for two cases that needed exactly that, decided the same
session). It's the wrong tool, and needless ceremony, for a smaller but
still real change — e.g. ADR-0004/0005's core Datalog/ASP/SMT semantics
decisions stand unchanged; only the host language and build-vs-adopt
framing shifted, each explained in a short in-body note.

## Decision
Add a fifth Status value: **`Amended by ADR-XXXX`**, distinct from
`Superseded by ADR-XXXX`:
- **Superseded by** — the ADR's core decision is reversed or replaced.
  The old ADR's body is historical record only; follow the new ADR.
- **Amended by** — the ADR's core decision still stands. A later ADR
  changed or added a real, binding constraint on top of it (not just a
  typo/link fix), explained either in the later ADR or in a short note
  added to the amended ADR's own body (as ADR-0004/0005 already did this
  session). The amended ADR's body remains authoritative except where the
  amending ADR says otherwise.

This ADR itself demonstrates the new value: see ADR-0001's updated Status
line, below.

## Consequences
- ADR-0001's Status line changes to `Accepted — Amended by ADR-0015` —
  not `Superseded`, because ADR-0001's core decision (use ADRs, Nygard
  format, numbered/immutable) is unchanged; only its status vocabulary
  gained a value. This ADR does not itself violate ADR-0001's "no edits"
  rule because it follows that rule: the change is a new ADR, not an edit
  to ADR-0001's Decision/Context text.
- ADR-0004 and ADR-0005's status lines should read `Proposed — Amended by
  ADR-0013` going forward, replacing the ad-hoc wording used before this
  ADR existed.
- Future "real but partial" changes use `Amended by`, not free-text
  workarounds. If an amendment later turns out to actually reverse the
  core decision, that's a sign a full supersession was needed instead —
  write one.
