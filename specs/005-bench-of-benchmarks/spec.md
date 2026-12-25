# Feature Specification: The Bench of Benchmarks, a Multi-Stage Harness with Failure Attribution

**Feature Branch**: `005-bench-of-benchmarks`

**Created**: 2026-12-22

**Status**: Draft

**Input**: User description: "A multi-stage benchmark harness (\"the bench of benchmarks\") that runs one real document through all four stages of the pipeline -- Extract, Ground, Decide, Plan -- checking ground truth at every stage boundary, not just the final verdict, so that when the final output is wrong the harness can attribute the failure to the specific stage that first diverged from expected, rather than only reporting an aggregate pass/fail. Extend benchmarks/grounding's existing Scenario/Condition/Outcome/Run/Report dataclass pattern. Today only two of the four stages are real: Decide and Plan. Extract and Ground have no callable interface to harness yet -- report them honestly as blocked. The new entity is a 'Case': one real source document (HVAC CITS 115) paired with independently-authored expected output at each stage boundary that exists today. Chain Decide's output into Plan's input for one real Case, record a per-stage Outcome at each boundary, and when the chained result diverges from expected, walk backward to the first stage that diverged, reported explicitly, never an unexplained score drop. Scope this session to proving the harness shape and failure-attribution mechanism end-to-end using the two real stages against the real HVAC CITS 115 content."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - A benchmark author runs one real standard through the chained pipeline and sees every stage's own result (Priority: P1) 🎯 MVP

Today, running `benchmarks/grounding`'s harness produces one figure per scenario: did the final classification match. It says nothing about whether a wrong answer came from the Decide stage or the Plan stage downstream of it. A benchmark author needs to run a real standard (HVAC CITS 115, not a synthetic two-clause example) through both of today's real stages chained together, and see each stage's own recorded result, not just the end.

**Why this priority**: every other capability in this feature (failure attribution, more Cases, eventually Extract/Ground) depends on per-stage recording existing first. Without it, there's nothing to attribute a failure *to*.

**Independent Test**: can be fully tested by running the harness against one real Case and confirming the produced report contains a distinct recorded Outcome for the Decide stage and a distinct recorded Outcome for the Plan stage, independent of whether either matches its expected ground truth.

**Acceptance Scenarios**:

1. **Given** a real Case built from HVAC CITS 115's rules and its real site fixture, **When** the harness runs it, **Then** the report contains one Decide-stage Outcome per derived requirement and one Plan-stage Outcome for the resulting capture plan, each independently inspectable.
2. **Given** the same Case, **When** the harness runs it, **Then** Decide's recorded open requirements (those it marked `cannot_evaluate` for missing evidence) are exactly the set handed to the Plan stage as input: the chain is real, not two independent runs that happen to be reported together.

---

### User Story 2 - A reviewer learns which stage actually broke, without re-running anything (Priority: P2)

Given a Case whose final (Plan) result doesn't match what was expected, a reviewer needs to know whether that's because Decide got a verdict wrong, or because Decide was right and Plan computed a bad plan anyway, without manually re-deriving the expected values themselves.

**Why this priority**: this is the actual payoff of composing stages instead of benchmarking them separately, but it only has something to attribute once User Story 1's per-stage recording is real.

**Independent Test**: can be fully tested by constructing a Case where the known, deliberately-introduced divergence originates at a specific stage, and confirming the harness's reported attribution names that exact stage, independent of whether any other Case passes cleanly.

**Acceptance Scenarios**:

1. **Given** a Case where the Decide stage's actual output diverges from its own expected ground truth, **When** the harness runs it, **Then** the report names Decide as the attributed failure point, with the specific requirement and the actual-vs-expected values that diverged.
2. **Given** a Case where Decide's actual output matches its expected ground truth exactly, but the Plan stage's actual output diverges from its own expected ground truth, **When** the harness runs it, **Then** the report names Plan as the attributed failure point, not Decide.
3. **Given** a Case where every stage's actual output matches every stage's own expected ground truth, **When** the harness runs it, **Then** the report records no attributed failure at all: agreement at every boundary is not silently treated as "nothing to check."

---

### Edge Cases

- What happens when a Case's own authored expectations are internally inconsistent (e.g. the expected Decide verdict for a requirement is `non_compliant`, but the expected Plan output treats that same requirement as already settled)? This is a Case-authoring error, not a pipeline bug, and must be surfaced as exactly that, not silently resolved in either stage's favor.
- What happens when every stage of the actual pipeline agrees internally with the *other* stages, but all of them disagree with the Case's independently-authored expectation starting from the very first stage? Attribution must still correctly name the first (Decide) stage. Internal self-consistency between Decide and Plan is not evidence that Decide itself is correct.
- What happens when a Case has zero open requirements (every requirement is already decidable, nothing for Plan to do)? The Plan-stage Outcome must still be recorded, showing a trivial (empty) plan, never silently omitted because there was "nothing to plan."

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: System MUST define a **Case**: one real source document paired with independently-authored expected output at each stage boundary that has a real implementation today (Decide, Plan). Ground truth MUST NOT be derived by running the pipeline under test: same FR-017 discipline the existing Decide-axis benchmark already enforces. For the Plan stage specifically, "independently authored" permits cross-checking against kb_asp_ia's real `compli plan` output for the same site under the same synthesized evidence (a different, independently-built real system, not the system under test), recorded once as the Case's expected value, not re-derived by running kb_asp_ia on every harness invocation.
- **FR-002**: System MUST provide at least one real Case built from the HVAC CITS 115 standard (kb_asp_ia's 9 hand-reviewed rules, `examples/hvac-compliance/rules.jsonl`) and its real site fixture (`datacenter01.lp`), including HVAC.2 (the 30–36 inch clearance rule) via a new `Range_clearance` requirement kind (two-sided: `min_feet`/`max_feet`) added as part of this feature. `Decide.evaluate`'s existing `Min_clearance` kind is one-sided (`>=`) and cannot represent it.
- **FR-002a**: The new `Range_clearance` kind MUST be supported everywhere `Min_clearance` already is for this feature's purposes: `Decide.evaluate` (compliant iff `min_feet <= measured <= max_feet`), `Solve.scope_of`'s fact translation (so `check_soundness` can reason about it), and the ASP soundness rules (overlapping-scope detection extended to cover it).
- **FR-003**: A rule from the source standard that cannot be represented even after FR-002a's extension, or that has no field-observable evidence at all, MUST be explicitly excluded from the Case with a named reason, never silently dropped. (HVAC.5: `process_only`, no observables. HVAC.7: needs a site-specific reference value, not a fixed constant. HVAC.9: photo-quality, not a grounding concern.)
- **FR-004**: System MUST chain the real Decide stage's output into the real Plan stage's input for one Case: every requirement derived from the Case is evaluated by Decide, the subset Decide marks `cannot_evaluate` for missing evidence becomes the open-requirement set, and that set is handed to Plan.
- **FR-005**: System MUST record a distinct Outcome per stage boundary for a Case run (at minimum one for Decide's per-requirement verdicts and one for Plan's resulting capture plan), never only a single end-to-end Outcome.
- **FR-006**: System MUST compare each stage's actual recorded Outcome against that stage's own expected ground truth from the Case, independently of whether any other stage's comparison passed or failed.
- **FR-007**: When the final (Plan-stage) result diverges from the Case's expected final output, system MUST walk backward through the recorded per-stage Outcomes and report the *first* stage (in pipeline order) whose actual result diverged from its own expected ground truth, together with the specific actual-vs-expected values at that stage.
- **FR-008**: System MUST report Extract and Ground as `blocked` with a named reason, matching the existing harness's convention for axes with no real implementation (FR-012), never a placeholder or fabricated result for a stage that doesn't exist yet.
- **FR-009**: System MUST extend the existing `Scenario`/`Condition`/`Outcome`/`Run`/`Report` pattern in `benchmarks/grounding`: a Case's report MUST be producible through the same `Report`-building code path used today, not a parallel reporting mechanism.
- **FR-010**: The harness MUST be runnable as a real, executable command producing a real report artifact (matching `run.py --axis decide`'s existing convention), not a design document, and not a dry run against mocked stages.

### Key Entities

- **Case**: a real source standard plus its real site/equipment fixture, paired with independently-authored expected output at each stage boundary that exists today (expected Decide verdicts per requirement, expected Plan capture plan). Excludes, by name and reason, any source rule that can't be represented yet.
- **Stage Outcome**: one stage's actual result for one Case run, compared against that stage's own expected value from the Case: a refinement of the existing `Outcome` concept, now scoped to a single stage boundary rather than assumed to be the end-to-end result.
- **Attribution Result**: the first stage (in pipeline order) whose Stage Outcome diverged from its own expected value, for a Case whose final result didn't match expected, absent entirely when every stage's Stage Outcome matched its own expectation.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Running the harness against the real HVAC CITS 115 Case produces a report containing a distinct recorded outcome for the Decide stage and for the Plan stage, 100% of the time the harness is run, never a single merged result.
- **SC-002**: For a Case constructed so the known divergence originates specifically at the Decide stage, the harness's reported attribution names the Decide stage, not Plan, and the reverse for a Case constructed so the divergence originates at Plan. Both constructed cases are part of this feature's own verification, not left to be discovered later.
- **SC-003**: Extract and Ground are reported as `blocked` with a specific, named reason in 100% of runs, never a fabricated pass/fail for either.
- **SC-004**: Given only the produced report, a reviewer can identify which stage caused a wrong final answer without re-running the harness or re-deriving any expected value themselves.

## Assumptions

- **Scope boundary, Extract/Ground**: both stay `blocked` for this feature. Wiring them for real is separate, later work, named explicitly rather than stubbed.
- **Scope boundary, Case coverage**: one real Case (HVAC CITS 115) is sufficient to prove the harness mechanism. The `Case` representation is a list from the start so adding more (the Level 3 DC power guideline, CrimpAnalysis's PUB 77355) later needs no redesign, but no second Case is authored in this feature.
- **Synthesized evidence over real equipment**: `datacenter01.lp` is a real equipment inventory, not a record of real field observations: no real field evidence exists for this fixture site. The Case's evidence values (what each piece of equipment was observed to show) are hand-constructed over the real equipment and real rules, not literally captured in the field. This is the same honest limit spec 002's own scenario set already lives with.
- **No new wire/UI surface**: the harness stays a Python CLI entry point, same as `run.py` today: no MCP tool, no web surface.
- **Reuses existing infrastructure, with one named exception**: `benchmarks/grounding`'s dataclasses are extended (not replaced) for the `Case`/`Stage Outcome`/`Attribution Result` concepts. `lib/decide`'s kernel and `lib/decide/solve.ml`'s planner are called as real library functions, not reimplemented, but per FR-002/FR-002a, `lib/decide` itself gains one new requirement kind (`Range_clearance`) as part of this feature, which is real, in-scope kernel work, not an API-compatible wrapper around something unchanged.
