# Feature Specification: Telecom Field Compliance Checklist

**Feature Branch**: `003-telecom-field-compliance`

**Created**: 2026-12-17

**Status**: Draft

**Input**: User description (synthesized from design conversation,
2026-12-17): "Guide a telecom field technician through compliance-bound
installation/maintenance work. The technician starts a job with an
initial set of known facts (job type, site type, equipment). As they work
the job, they discover new facts on-site (an unexpected condition, a
different equipment type than expected, a code violation found in
existing wiring). Each new fact can change which compliance requirements
now apply and what the technician must do next — a dynamic checklist, not
a fixed one computed once at job start. v1 scope: batch re-derivation, not
true real-time streaming — given a complete fact set for a point in the
job, compute the full current checklist; re-run given an updated fact set,
get a correctly different checklist. Out of scope for v1: a solver
(ASP/Clingo) is not wired in unless real historical job data shows a case
with genuine combinatorial choice among multiple valid next steps under a
real constraint — if every case is 'here's what's required, no real
choice,' Solve is not built for this MVP. This is the first real build
under the telecom beachhead (ADR-0024), the first thing to actually use
the grounding gate (ADR-0011/0018/0019) and the mandatory Decide-stage
structural-soundness check (ADR-0017) end to end."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Compute the correct checklist from a known fact set (Priority: P1)

A field technician (or the system on their behalf) has an initial set of
facts about a job (job type, site conditions, equipment present). Given
those facts and the applicable compliance rule set, the system computes
the full set of requirements/next-steps that currently apply — the
baseline "what do I need to do" answer, with no re-derivation involved
yet.

**Why this priority**: Without a correct baseline computation, there's no
foundation for the dynamic/re-derivation story that's the actual point of
this feature. This also is the first real exercise of the grounding gate
and the Decide-stage structural-soundness check (ADR-0017) — if this
doesn't work, nothing downstream can be trusted either.

**Independent Test**: Given a historical job's starting fact set and its
real-world outcome/requirement list (from partner data), compute the
checklist and compare against what was actually required — independent of
whether any re-derivation or solver integration exists.

**Acceptance Scenarios**:

1. **Given** a complete, correctly-grounded fact set for a job, **When**
   the checklist is computed, **Then** it matches the compliance rule
   set's required next-steps for those facts, with a full execution trace
   (which rule/row produced each item).
2. **Given** a fact set with a gap the rule set has no coverage for (no
   row matches, no default), **When** the checklist is computed, **Then**
   the system reports that gap explicitly and routes it to human review
   (ADR-0014) — never a silently incomplete checklist.
3. **Given** a fact that fails to ground (missing required field, value
   outside a declared set), **When** the checklist computation is
   attempted, **Then** that specific fact is routed to human review
   (ADR-0014) with the reason, checklist computation proceeds with the
   remaining grounded facts, AND the checklist carries that pending-review
   fact's area as a non-actionable/stop-work item — **never** a checklist
   that reads as complete and happens to be less restrictive than reality
   because the blocking fact hasn't resolved yet (see Edge Cases: this was
   flagged as backwards in an earlier draft of this spec and corrected
   here).

---

### User Story 2 - Checklist changes correctly when a new fact is discovered (Priority: P1)

Partway through a job, the technician discovers something new (an
unexpected condition, a different equipment type, a code violation in
existing work). That fact is asserted into the fact log. The checklist is
recomputed — in v1, as a fresh batch computation over the updated fact
set, not a live streaming update — and must correctly reflect the new
requirement(s) the new fact introduces, including removing now-irrelevant
items and adding newly-required ones.

**Why this priority**: This is the actual differentiator this feature
exists to prove — a fixed, point-in-time checklist is something any
generic form or basic LLM prompt can produce; a checklist that correctly
changes shape when the facts change, with a traceable reason, is what a
plain LLM-with-guardrails competitor can't easily fake. Equal priority to
User Story 1 because an untested baseline makes this story unverifiable.

**Why batch, not streaming, for v1**: true incremental re-derivation
(only recompute what the new fact actually affects, live, as it's
asserted) is a real incremental-Datalog engineering problem — this
session's technical review flagged it as the second-largest native-
engineering investment in the whole architecture. Batch re-derivation
(recompute the whole checklist fresh from the full updated fact set)
proves the same correctness property — the checklist changes, correctly,
when facts change — without requiring that engine to exist yet. Streaming
is a tracked v1.1+ upgrade, not a v1 requirement.

**Independent Test**: Take a historical job's fact sequence (initial facts,
then a later-discovered fact), compute the checklist at both points, and
confirm the second checklist matches what the rule set requires given the
full updated fact set — including that it's provably different from the
first wherever the new fact changed what's required.

**Acceptance Scenarios**:

1. **Given** a checklist computed from an initial fact set, **When** a new
   fact is asserted that changes which rule-set rows apply, **Then**
   recomputing the checklist against the updated fact set produces a
   checklist that correctly adds/removes items versus the first
   computation, with a trace showing which new fact caused each change.
2. **Given** a new fact that does *not* change what's required (confirms
   an existing assumption, doesn't trigger any different row), **When**
   the checklist is recomputed, **Then** it is unchanged — recomputation
   must not introduce spurious differences.
3. **Given** two facts asserted in sequence that are mutually
   inconsistent for the same attribute (a correction, not a contradiction
   — e.g. "equipment type: X" then "equipment type: Y"), **When** the
   checklist is recomputed, **Then** it reflects only the latest
   (corrected) value, consistent with the fact log's supersession
   semantics (spec 001).

---

### User Story 3 - Guide a choice among multiple valid next-steps, only if one is found (Priority: P3)

If historical job data surfaces a real case where more than one next-step
is validly required-compliant under the current facts, and choosing
between them depends on a real constraint (e.g. technician availability,
time window, sequencing dependency) rather than being arbitrary, the
system should narrow an LLM's output to only the solver-validated valid
choices (the "constrain-then-generate" pattern from this session's design
conversation) rather than letting it generate freely or picking
arbitrarily.

**Why this priority**: Explicitly conditional and lowest priority — this
story only has a reason to exist if User Stories 1-2 surface a real case
needing it. Building the Solve/ASP integration (ADR-0013/0019/0023)
speculatively, before any historical case is found that actually needs
it, repeats the exact over-engineering mistake this session's technical
review flagged in the original architecture (formal-methods stages built
before a single validated need). If no such case is found, this story is
correctly never built for v1, not a failure to complete it.

**Independent Test**: Once (and only once) a historical case with genuine
combinatorial choice is identified, confirm the solver-backed candidate
set is correct (matches all and only the valid next-steps), and that an
LLM asked to proceed is constrained to that set rather than free-generating.

**Acceptance Scenarios**:

1. **Given** a historical job case with more than one compliant valid
   next-step under a real constraint, **When** the reasoning-backend
   boundary (ADR-0013/0019) is invoked, **Then** it returns exactly the
   set of constraint-satisfying choices, with the constraint that ruled
   out each excluded option.
2. **Given** that candidate set, **When** an LLM is asked to recommend
   the next step, **Then** its output is restricted to the returned set —
   an output outside that set is rejected, not passed through.

---

### Edge Cases

- What happens when the rule set itself changes (a new code revision)
  mid-job? The rule-set version in effect at computation time is recorded
  with the checklist (ADR-0022); a later rule-set change doesn't
  retroactively alter an already-computed checklist, but a fresh
  recomputation after the change uses the new version and may differ —
  this difference must be traceable to the rule-set version change, not
  mistaken for a fact-driven change.
- What happens when two technicians (or a technician and an automated
  sensor) assert conflicting facts about the same job near-simultaneously?
  Handled by the fact log's existing conflict semantics (spec 001) — both
  preserved, a deterministic current value, full history retained.
- What happens when historical partner data for validation doesn't exist
  yet (Onevizion/carrier data access not yet confirmed)? See Assumptions —
  this feature's validation is blocked on that access; the feature can be
  built and self-tested against synthetic job scenarios in the meantime,
  but is not considered validated until real historical data confirms it.
- **What happens while a grounding-failure fact sits in human review**
  (the "technician in a crawlspace" case)? The default MUST be stop-work,
  not proceed-with-what-grounded: a checklist with any pending-review item
  is non-actionable for the area that fact would affect until it resolves
  — the system never silently serves a *less* restrictive checklist than
  reality just because a blocking fact hasn't cleared review. This
  corrects FR-002/US1-AC3's original phrasing, which (as first drafted)
  read as "proceed regardless," the opposite of the safe default.
- What happens when evaluation time itself changes between two
  recomputations with no new or changed fact (a `valid_until` elapses
  between runs)? This must be distinguishable from a fact-driven or
  rule-set-driven change — see FR-009.
- **Known v1 limitation, not solved by this spec**: a `Derived` fact
  computed from a premise that is later superseded (e.g. equipment type
  corrected from X to Y) is not automatically invalidated or recomputed —
  `supersedes: FactId?` (ADR-0018) is a manual pointer, not a dependency
  graph. A stale derived fact can be re-consumed by a later batch
  recomputation. This is a real gap, named here rather than silently
  assumed solved; closing it requires either a dependency-tracking
  mechanism or a policy of re-deriving all `Derived` facts on any premise
  supersession — neither is specified by this spec, and building either
  is out of scope until real data shows it actually bites.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: System MUST compute a checklist (the full set of currently-
  applicable compliance requirements/next-steps) from a given grounded
  fact set and a specific rule-set version, with a full execution trace
  (ADR-0017).
- **FR-002**: System MUST reject any fact that fails to ground (ADR-0011/
  0018/0019) by routing it to human review (ADR-0014) with a specific
  reason, rather than silently coercing, skipping, or retrying it.
- **FR-003**: System MUST recompute the checklist, on demand, against a
  full updated fact set (batch, not streaming, for v1) and the result
  MUST correctly reflect every fact-driven change — additions, removals,
  and no-changes — with each change traceable to the specific fact that
  caused it.
- **FR-004**: System MUST record, with every computed checklist, the
  rule-set version (ADR-0022) used, so a later rule-set change is never
  confused with a fact-driven change.
- **FR-005**: System MUST report a gap in rule-set coverage (no row
  matches a given fact combination, no default) explicitly, never as a
  silently incomplete checklist, AND MUST treat a fact stuck in human
  review (FR-002) the same way — a checklist is never served as complete
  while a fact that could affect it is still unresolved; the affected area
  defaults to stop-work/non-actionable, not to "proceed on what's
  grounded so far."
- **FR-006 (corrected — see Edge Cases/this FR's original phrasing
  conflicted with FR-001/ADR-0017)**: System MUST NOT invoke the
  reasoning-backend boundary (ADR-0013/0019/0023) for a **job-scoped
  enumeration or optimization query** (asking "what are the valid choices
  for *this* job") unless a specific historical case has been identified
  that requires genuine combinatorial choice under a real constraint —
  this gate applies only to that query shape. It does NOT apply to a
  **rule-set-level satisfiability/validity query** (checking the rule
  set's own exhaustiveness/non-overlap/non-contradiction, ADR-0017) —
  that query is mandatory for every rule-set version regardless of this
  gate, since ADR-0017 already requires it unconditionally. Conflating
  these two query shapes under one ban is what made the original FR-006
  contradict FR-001; they are now distinguished explicitly.
- **FR-007**: Where FR-006's job-scoped-query gate is met and a reasoning
  backend is invoked for that purpose, any LLM-generated recommendation
  MUST be restricted to the backend's returned valid-choice set; an
  out-of-set recommendation MUST be rejected, not passed through.
- **FR-008**: System MUST NOT implement true streaming/incremental
  re-derivation in v1 — batch recomputation on demand is the full v1
  requirement; this is an explicit descope, not an oversight.
- **FR-009**: Every checklist recomputation MUST record the evaluation
  timestamp used for freshness checks (ADR-0018's `is_current`),
  alongside the rule-set version (FR-004). A diff between two
  computations MUST be classified as fact-driven, rule-set-version-driven,
  or expiry-driven (a `valid_until` elapsing between runs with no new
  fact and no rule-set change) — these are three distinct causes and MUST
  NOT be conflated; a technician needs to know "you no longer need this"
  (fact changed) from "we no longer know that's true" (just went stale)
  as different statements.

### Key Entities *(include if feature involves data)*

- **Job**: a single field-work engagement (installation, maintenance,
  inspection) a technician is assigned to; the entity on which grounded
  facts (spec 001) accumulate over its lifetime.
- **On-Site Fact**: a `Term[Grounded]` (ADR-0011/0018/0019) asserted
  about a Job — initial facts known at job start, or facts discovered by
  the technician mid-job. Carries provenance class and validity window
  like any other grounded fact.
- **Compliance Rule Set**: the versioned (ADR-0022) Decide-stage decision
  table (ADR-0017) encoding which requirements apply under which fact
  combinations, for a given code/standard/installation guideline.
- **Checklist**: the computed output — the set of currently-applicable
  requirements/next-steps for a Job's current fact set under a specific
  Compliance Rule Set version, with its execution trace.
- **Checklist Item**: one requirement/next-step within a Checklist,
  traceable to the specific rule-set row(s) and fact(s) that produced it.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Given a historical job's starting fact set and its
  real-world required-actions record, every validation case provided by
  the design partner resolves to exactly one of three dispositions: (a)
  the computed checklist matches the real-world record, (b) a mismatch is
  traced to a specific, named rule-set gap (FR-005), or (c) the
  historical job itself was non-compliant with its own applicable rule
  set — this third disposition is the product's actual value (catching a
  real miss), not a failure of this criterion, and MUST be distinguished
  from (b) rather than folded into "unexplained discrepancy."
- **SC-002**: Given a historical job's fact sequence (initial facts, then
  a later-discovered fact that's known to have changed requirements), the
  recomputed checklist correctly differs from the first in 100% of such
  validation cases, with each difference traceable to the specific fact
  that caused it.
- **SC-003**: Zero facts used in any computed checklist lack provenance
  class and validity-window data (ADR-0018) — no exceptions, no
  "legacy"/ungrounded fact path.
- **SC-004 (corrected — restated as a checkable test, not a count)**:
  Zero historical validation cases exhibit the concrete trigger for
  FR-006's job-scoped-query gate: two or more jobs with *identical*
  grounded fact sets that recorded *different* compliant actions, where
  the rule set's hit policy doesn't already determine the choice between
  them. If even one such case is found, that's the signal (per FR-006)
  to scope User Story 3 in — this is mechanically checkable against the
  historical data, not a judgment call, and is not a failure of this
  feature's scoping either way.
- **SC-005**: A technical reviewer at the design partner (Onevizion or a
  carrier), given the checklist output and its trace for a historical job,
  can independently confirm whether the computed checklist was correct
  without being told the answer first.

## Assumptions

- This feature is the first real build under the telecom beachhead
  (ADR-0024) and depends on that vertical decision holding; if the
  vertical pivots again, this feature's domain content (compliance rule
  sets, job/fact shapes) is telecom-specific and would need rescoping, but
  its architecture (grounding gate, batch Decide, conditional Solve) is
  vertical-agnostic by design (consistent with ADR-0024's own caveat).
- Historical job data with known-correct outcomes, from Onevizion or a
  carrier design partner, is required to satisfy SC-001/SC-002/SC-005.
  This access is not yet confirmed as of this spec's writing — building
  against synthetic scenarios can start in parallel, but this feature is
  not considered validated until real data confirms it. The legal billing
  review advisory relationship, raised earlier in this session's design
  conversation, remains a candidate fallback source of real historical
  decision data with ground truth, if telecom data access is slower to
  arrive than the build.
- "Compliance rule set" content (the actual codes/standards a telecom
  field job must satisfy) is not sourced or encoded by this spec — that's
  a design-partner-conversation input, not a specification question.
- Per FR-006/FR-008, this spec deliberately does not include: a
  from-scratch incremental Datalog engine, a job-scoped Solve-stage/ASP
  integration, or an LLM-reasoning-agent integration — note FR-006 (as
  corrected) still requires the mandatory rule-set-level soundness query
  through the same boundary; what's excluded is only the job-scoped
  choice query. All three excluded pieces are real, independently-
  trackable future features if validated need emerges, not
  silently-assumed parts of this one.
- A computed checklist MUST persist the exact fact-set snapshot (which
  facts, which rule-set version, which evaluation timestamp per FR-009)
  it was computed from — without this, a shown checklist isn't actually
  replayable under ADR-0022's guarantee, it's just a result that happened
  once. This is a requirement this spec's first draft left implicit;
  stated explicitly here.
