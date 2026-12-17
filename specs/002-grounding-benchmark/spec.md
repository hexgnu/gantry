# Feature Specification: Grounding Benchmark

**Feature Branch**: `002-grounding-benchmark`

**Created**: 2026-12-08

**Status**: Draft

**Input**: User description (revised 2026-12-17 — rescoped from insurance
to telecom per [ADR-0024](../../docs/adr/0024-beachhead-vertical-telecom.md);
original insurance framing preserved in git history, not restated here):
"Build a repeatable evaluation harness that proves (or disproves) whether
Gantry's symbolic grounding is fundamentally better than calling an LLM
directly, across two axes: (1) the Infer axis — memory/temporal
grounding, comparing the fact-grounding-log feature against LLM-only,
RAG, and naive-key-value baselines — and (2) the Solve axis —
combinatorial/optimization grounding, comparing an ASP/SMT-backed solver
against LLM-only and LLM-writes-its-own-solver-code baselines, informed
by published NPHardEval/OptiMUS results. Primary user is the Gantry
team, needing a defensible numeric answer for build decisions and
skeptical design partners/investors; secondary user is a technical
evaluator at a prospective telecom design partner who needs to trust the
result independently. Build on an existing, independently-maintained
benchmark's task design and an existing, independently-maintained
evaluation library rather than inventing either from scratch. Scope
limited to the telecom field-compliance beachhead vertical (job/
technician/equipment facts, not claims); no other verticals yet. Solve
axis is specified but explicitly blocked on a Solve-stage tool that
doesn't exist yet. Grading uses a four-way outcome taxonomy (True/False/
Grey-true/Grey-false), mechanically checked against ground truth wherever
possible. The Gantry condition's benchmark question shifts from 'can it
remember/solve' to 'does it faithfully use the tool result it was given'
— a distinct tool-trust metric. Gantry itself is an integration layer
called by an existing field-service platform (ADR-0020's MCP surface),
not a system with its own UI — the benchmark evaluates the grounding
layer's behavior, not a product experience."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Get a defensible numeric answer for the Infer axis (Priority: P1)

The Gantry team needs to know, with real numbers rather than intuition, whether grounding an agent's facts in an immutable log actually produces better outcomes than letting the agent rely on its own context window, a semantic-retrieval system, or a plain persisted-state store. They need this to decide whether to keep investing in the fact-grounding-log feature and to show skeptical design partners and investors something more convincing than a architecture diagram.

**Why this priority**: This is the whole point of building a benchmark at all — without a result for at least one axis, there is nothing to show anyone, and no evidence to base the next investment decision on.

**Independent Test**: Run the harness against a fixed set of telecom field-compliance scenarios (job/technician/equipment facts, not claims) with all four Infer-axis conditions (LLM-only, RAG, naive-key-value, Gantry fact log) using the same underlying model, and produce a report showing each condition's accuracy broken down by question type and scenario length — independently of whether the Solve axis or external-evaluator trust story exists yet.

**Acceptance Scenarios**:

1. **Given** a fixed set of scenarios where facts are asserted, corrected, and later probed, **When** the harness runs all four conditions against them, **Then** it produces a report showing each condition's rate of correct current-state answers, correct point-in-time answers, and correct provenance answers.
2. **Given** the same report, **When** the team reviews scenario length broken out separately, **Then** they can see whether and how each condition's accuracy changes as the number of facts/turns grows.
3. **Given** the Gantry condition specifically, **When** the report is produced, **Then** it includes a separate figure for how often the agent had a correct tool answer available but stated something inconsistent with it anyway — not folded into its accuracy number.

---

### User Story 2 - Make the result trustworthy to a skeptical outsider (Priority: P2)

A technical evaluator at FieldOS (the field-service platform Gantry integrates with as a grounding layer — see ADR-0020/0024, specs/003) is asked to assess whether Gantry's grounding claim is real or marketing. They should be able to review the benchmark's methodology and per-scenario results and reach their own conclusion, rather than being asked to take the vendor's summary on faith.

**Why this priority**: A benchmark the team runs on itself and reports only a headline number from is not more convincing than the architecture-diagram problem it's meant to solve. This priority is what turns the P1 result into something usable in a sales or fundraising conversation.

**Independent Test**: Hand the report and methodology (not the underlying team) to someone unfamiliar with the project, and confirm they can correctly state which conditions outperformed which others, and roughly by how much, using only what's in the report.

**Acceptance Scenarios**:

1. **Given** the Infer-axis report, **When** an outside technical reviewer inspects it without talking to the team, **Then** they can correctly rank the four conditions and cite the specific scenario categories where each one failed.
2. **Given** the same report, **When** the reviewer asks "how was this graded," **Then** the answer is traceable to a mechanical ground-truth check for the majority of outcomes, with judgment-based grading clearly marked as such for the remainder.

---

### User Story 3 - Extend the same proof to the Solve axis once it's buildable (Priority: P3)

Once a Solve-stage tool exists, the team needs the equivalent numeric comparison for combinatorial/optimization tasks (for example, assigning claims to adjusters under licensing and caseload constraints) — without having to redesign the benchmark methodology from scratch at that point.

**Why this priority**: This axis is explicitly blocked today — there is no Solve-stage tool to test. It's specified now so the Infer-axis methodology and the Solve-axis methodology stay consistent, but it delivers no value until its dependency exists, which is why it's P3, not P1 or P2.

**Independent Test**: Once a Solve-stage tool exists, the Solve-axis scenarios and grading rules in this spec require no new design decisions to execute — only running them.

**Acceptance Scenarios**:

1. **Given** a Solve-stage tool exists, **When** the harness runs the Solve-axis scenarios across its three conditions (LLM-only, LLM-writes-own-solver-code, Gantry solver-tool), **Then** it produces a report using the same four-way outcome taxonomy and the same reporting shape as the Infer-axis report.
2. **Given** the Solve-stage tool does not yet exist, **When** someone attempts to run the Solve axis, **Then** the harness clearly reports that this axis cannot run yet and why, rather than failing silently or producing a placeholder result.

---

### Edge Cases

- What happens when an optimization scenario (Solve axis) has multiple equally-optimal solutions? (Grading must accept any solution that achieves the known-optimal objective value, not just one canonical answer.)
- What happens when a scenario's ground truth is itself ambiguous or was mis-specified during scenario design? (Such scenarios must be identifiable and excluded/fixed, not silently graded against a wrong answer.)
- What happens when the underlying model is updated between benchmark runs? (Every run records which model/version was used; results across different model versions are not presented as directly comparable.)
- What happens when the judgment-based (Grey-band) grading step disagrees with itself on a re-run of the same ambiguous case? (The harness must surface this inconsistency rather than silently picking one answer, since it's evidence the judgment step itself needs tightening.)
- What happens when a baseline condition (e.g. RAG) would require production-grade infrastructure to implement properly? (A minimal, good-faith implementation is sufficient and expected — see Assumptions; the baseline exists to establish a reasonable floor, not to be a shippable RAG product.)

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: Harness MUST run the same fixed set of scenarios against every Infer-axis condition (LLM-only, RAG, naive-key-value, Gantry fact log), holding the underlying model constant across conditions so the comparison isolates the memory architecture.
- **FR-002**: Harness MUST classify every scenario outcome into exactly one of True, False, Grey-true, or Grey-false, using a mechanical ground-truth check wherever an outcome is directly verifiable, and reserving judgment-based grading only for outcomes with no directly checkable ground truth.
- **FR-003**: Harness MUST report, per condition, the proportion of outcomes in each of the four buckets, broken out by question category (current-state, point-in-time, provenance) and by scenario length/complexity.
- **FR-004**: Scenario design MUST be built on an existing, independently-published benchmark's task categories rather than invented from scratch, so results remain comparable to already-published baseline numbers for those same task categories.
- **FR-005**: The judgment-based (Grey-band) portion of grading MUST use an existing, independently-maintained evaluation library rather than a bespoke grading pipeline built from scratch for this feature.
- **FR-006**: Every harness run MUST record which underlying model and model version was used, so results remain interpretable as models change over time.
- **FR-007**: For every Gantry condition, the harness MUST additionally report a tool-trust/override rate — the rate at which the agent had access to a correct tool-provided answer but stated something inconsistent with it — reported separately from that condition's accuracy figure.
- **FR-008**: All scenarios in this release MUST be grounded in the telecom field-compliance domain (job/technician/equipment facts, consistent with specs/003's grounded-evidence-evaluation scope) per [ADR-0024](../../docs/adr/0024-beachhead-vertical-telecom.md); scenarios from other verticals are explicitly out of scope for this release. (Rescoped from an original insurance-claims framing — see git history for that version.)
- **FR-009**: For any outcome with a mechanically-checkable ground truth, re-running the harness against the same scenario and condition MUST produce the same classification every time.
- **FR-010**: The harness's report MUST be reviewable by someone outside the company without further explanation from the team — methodology, the scenario set, and per-outcome classifications must all be inspectable, not just a summary score.
- **FR-011**: The harness MUST define a Solve-axis comparison (LLM-only, LLM-writes-own-solver-code, Gantry solver-tool), using the same four-bucket taxonomy and an existing published benchmark's task design, structured so it is executable once a Solve-stage tool exists — execution itself is not required until that dependency exists.
- **FR-012**: When an axis or condition cannot be run due to a missing dependency, the harness MUST clearly report that fact and why, rather than skipping it silently or substituting a placeholder result.

### Key Entities *(include if feature involves data)*

- **Scenario**: a single benchmark task instance — for the Infer axis, a sequence of asserted/corrected facts plus one or more probe questions; for the Solve axis, a single constrained-optimization problem instance — each with a known, checkable ground truth.
- **Condition**: one architecture under test (LLM-only, RAG, naive-key-value, Gantry fact log for the Infer axis; LLM-only, LLM-writes-own-solver-code, Gantry solver-tool for the Solve axis).
- **Outcome**: the result of running one scenario against one condition, classified as True, False, Grey-true, or Grey-false.
- **Run**: one full execution of the harness across all scenarios and all currently-runnable conditions on one axis, tagged with the model/version used, producing a Report.
- **Report**: the aggregated, inspectable output of a Run — per-condition and per-category accuracy breakdowns, plus the tool-trust/override figure for Gantry conditions.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: The harness produces a complete Infer-axis report across all four conditions on its first run, with every outcome traceable to the reasoning behind its classification.
- **SC-002**: The report's methodology and task categories are recognizable against at least one already-published external benchmark's results, so the numbers can be discussed in the same terms as that external benchmark rather than as an unverifiable in-house figure.
- **SC-003**: A technical reviewer outside the company, given only the report and its methodology, correctly ranks the four Infer-axis conditions and names the specific question categories where each underperforms, without needing to ask the team anything.
- **SC-004**: Every run's report states the Gantry condition's tool-trust/override rate as a distinct figure, never merged into its accuracy number.
- **SC-005**: Re-running the harness against an unchanged scenario set and model version reproduces identical True/False classifications 100% of the time.
- **SC-006**: Once a Solve-stage tool exists, running the Solve-axis comparison requires no new scenario-design or grading-methodology decisions — only execution against already-specified scenarios.

## Assumptions

- A minimal, good-faith RAG baseline (a simple semantic index over the same asserted facts rendered as short documents) is sufficient for this benchmark; it is a comparison floor, not a shippable RAG product.
- A minimal naive-key-value baseline (current-value-only storage, no history) exists purely as a control to isolate what "having persistent state at all" buys you, separate from what time-travel/provenance buys on top of it.
- "An existing, independently-maintained evaluation library" and "an existing, independently-published benchmark's task categories" (FR-004, FR-005) refer to the specific choices already settled in prior planning discussion for this feature's design phase — this spec records the requirement, not the specific product names, consistent with keeping implementation choices out of the specification itself.
- The underlying LLM is held constant and version-pinned within a single run across all conditions, so the comparison isolates the memory/reasoning architecture rather than model quality; cross-run comparisons across different model versions are informational, not treated as apples-to-apples.
- Telecom field-compliance scenarios (job/technician/equipment facts) are synthetic, programmatically generated with known ground truth — not drawn from real FieldOS customer data, consistent with the fact-grounding-log feature's own demand-validation-stage scope. Real FieldOS evaluation data remains a future validation step (see specs/003's Assumptions), not a dependency of this harness being buildable.
- The Solve-axis user story is specified in full now but is explicitly blocked on a Solve-stage tool that does not yet exist (see `docs/adr/0005-solve-stage-asp-smt-dual-backend.md`, status Proposed, amended by `docs/adr/0013-reasoning-agent-pluggable-backend.md` — Solve is now a pluggable, shelled-out boundary rather than a from-scratch-build commitment, which changes what "a Solve-stage tool exists" means architecturally but not this spec's requirement); this feature does not include building that tool.
