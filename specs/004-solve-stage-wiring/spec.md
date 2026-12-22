# Feature Specification: Solve-Stage Wiring — Rule-Set Soundness + Evidence-Capture Planning

**Feature Branch**: `004-solve-stage-wiring`

**Created**: 2026-12-21

**Status**: Draft

**Input**: User description: "Wire the Solve stage (ASP/Clingo) for real into the Decide kernel. Today lib/reasoning_backend (ADR-0023) and bin/spike/reasoning_demo.ml only prove the wire contract works against a synthetic technician-assignment problem over subprocess clingo --outf=2 -- nothing in lib/decide actually calls it. Two real, concrete uses should finally land: (1) ADR-0017's mandatory per-rule-set-version structural-soundness check (exhaustiveness/non-overlap/non-contradiction via a SAT/SMT query through the Solve boundary) which lib/decide currently has no backend for at all, and (2) a minimum-cost evidence-capture plan -- given a requirement set and which facts are still missing, what's the cheapest set of facts to go capture, especially where two differently-phrased requirements turn out to be satisfied by the same captured evidence (the same shape kb_asp_ia's and golden_standards' ASP planners already solve for real, which Gantry does not yet). Scope to real, grounded Decide-stage data (Core.grounded term / lib/factlog facts), not a new synthetic benchmark. Follow ADR-0005 (ASP for combinatorial choice, SMT for theory-laden constraints) and ADR-0023's wire contract exactly; this feature is what finally makes Decide's Solve dependency (ADR-0017) real instead of aspirational."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - A rule-set author learns their rule set is unsound before it ever produces a real verdict (Priority: P1)

A compliance rule-set author (or the process that promotes a new `rule_set_version`) needs to know, before that version is ever used to evaluate a real job, whether its rules leave some input combinations unhandled (not exhaustive), let two rules silently fight over the same input where only one winner is allowed (overlap), or produce contradictory outputs for the same reachable input. Today nothing checks this — a rule set can be deployed and start producing verdicts with no structural guarantee behind it at all, which is exactly the gap ADR-0017 identifies as the thing standing in for the Prove stage's dropped per-decision certificate.

**Why this priority**: ADR-0017 already states this is non-negotiable — "a `Term[DecideApproved]` result cannot be constructed under a rule-set version that hasn't passed this check." Everything else in Decide's trust story depends on this existing for real, not just being documented as a requirement.

**Independent Test**: Can be fully tested by running the soundness check against a known-good rule set (passes) and a deliberately broken one (fails with a specific counterexample input) — independent of whether any evidence-capture planning exists at all.

**Acceptance Scenarios**:

1. **Given** a rule-set version whose rules cover every reachable input combination for its requirement kind, with no two rules producing conflicting outputs on any shared input, **When** the structural-soundness check runs against that version, **Then** it reports pass, and that version becomes usable to construct verdicts.
2. **Given** a rule-set version with an input combination no rule handles and no declared default covers, **When** the structural-soundness check runs, **Then** it reports fail with the specific uncovered input as a counterexample, and that version cannot be used to construct a verdict until fixed.
3. **Given** a rule-set version already checked and cached as passing, **When** a second evaluation runs under that same version, **Then** the check is not re-run — the cached result is reused.
4. **Given** the Solve backend is unreachable or returns a malformed response while checking a rule set's soundness, **When** that check is requested, **Then** the caller receives an explicit "soundness unknown" failure, never a silent pass.

---

### User Story 2 - A caller learns the cheapest way to close out every open requirement on a job (Priority: P2)

Given a set of requirements that are not yet satisfied because some needed facts haven't been captured yet, a caller (a field app, a dispatcher, a batch job) wants to know the minimum set of facts someone actually has to go capture so that every one of those requirements ends up settled — including the case where capturing one fact also satisfies a second, differently-phrased requirement that turns out to resolve to the same underlying fact. Gantry has no such capability today; kb_asp_ia and golden_standards already solve this shape of problem for their own domains.

**Why this priority**: this is the concrete, demonstrable proof that Gantry's Solve stage does something kb_asp_ia/golden_standards already do for real — it's the generalization step, not the trust-gating step P1 is, so it's real but secondary.

**Independent Test**: Can be fully tested by handing the planner a set of open requirements where two of them resolve to the same already-grounded fact and confirming the returned plan captures that fact once, settling both — independent of whether the structural-soundness check (User Story 1) is wired to the same requirement set.

**Acceptance Scenarios**:

1. **Given** three open requirements that each need a distinct fact, **When** an evidence-capture plan is requested, **Then** the plan recommends capturing all three — there is no cheaper valid arrangement.
2. **Given** two open requirements that, once resolved to actual entity/attribute identity, turn out to require the very same fact, **When** a plan is requested, **Then** the plan recommends capturing that fact once, and reports both requirements as settled by it.
3. **Given** an open requirement set the Solve backend cannot solve within its allotted time, **When** a plan is requested, **Then** the caller receives an explicit timeout failure, never a partial or guessed plan.
4. **Given** the Solve backend (clingo) is not installed/reachable in the current environment, **When** a plan is requested, **Then** the caller receives an explicit "solve backend unavailable" failure, never a plan computed by some other, unstated method.

---

### Edge Cases

- What happens when a rule set has no reachable inputs at all for its requirement kind (e.g. a kind with no real-world instances yet)? The soundness check should still produce a definite pass/fail, not a vacuous or undefined result.
- What happens when two open requirements share a fact at the exact entity+attribute level but ask for the fact at different, incompatible points in time (`asof`/`valid_until` don't overlap)? They must not be treated as resolvable by the same capture.
- What happens when a caller requests an evidence-capture plan for a requirement that has already been fully satisfied (nothing open)? It must be reported as already-settled, not included in the capture list, and not an error.
- What happens when the Solve backend process crashes mid-call (non-zero exit, not a timeout)? Must surface as the `backend_error` status already defined by ADR-0023, not be confused with `timeout` or `malformed_response`.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: System MUST check a rule-set version's structural soundness — exhaustiveness (every reachable input is handled by some rule or a declared default) and non-contradiction (no two rules that can both fire produce conflicting outputs for the same reachable input) — via a query through the existing Solve boundary (ADR-0023), not a new parallel mechanism. The check runs directly against `lib/decide`'s existing hand-written branches per `requirement_kind` (today: `min_clearance`'s `Absent`/`Conflicting`/numeric-compare logic, `required_evidence_present`'s boolean-present logic) as they exist today — not against a new authored decision-table/hit-policy representation. Building that generic representation is deliberately separate, later work (ADR-0006/0017's literal "rows"/"hit policies" language describes a target this feature does not build).
- **FR-002**: System MUST cache a rule-set version's soundness result keyed by that version, per ADR-0022, and MUST NOT re-run the check for a version already checked. *(Scope note: this feature's own library (`lib/decide`/`lib/reasoning_backend`) returns a soundness result that is cacheable by version — it does not implement the cache itself. There is no real caller yet to size a cache's actual shape against; see plan.md's Known Gap #1. This MUST is satisfied once a caller implements the cache against the result this feature provides, not by this feature alone.)*
- **FR-003**: System MUST refuse to construct a verdict under any rule-set version that has not recorded a passing soundness result — including a version whose check has never run and one whose check has run and failed. *(Scope note: enforcing this is a caller's obligation at the point a verdict would be constructed — e.g. `bin/decide` or an MCP surface, neither of which exists yet. This feature makes the obligation checkable (`check_soundness` returns a real, inspectable result); it does not itself gate verdict construction, since it has no notion of "a verdict is about to be constructed." See contracts/solve-module-contract.md's "Caller obligation" note.)*
- **FR-004**: A failed soundness check MUST report a specific counterexample input, not just a pass/fail bit.
- **FR-005**: Given a set of currently-open requirements (requirements whose satisfying facts are not yet present/grounded), System MUST compute the minimum number of facts to capture such that every requirement in that set becomes settled, where "settled" means either its own fact was captured, or it resolves to the same entity+attribute as a fact already captured for another requirement in the plan.
- **FR-006**: System MUST only treat two open requirements as settleable by the same captured fact when they resolve to the identical (entity, attribute) pair in the grounded fact store — never by a fuzzy, confidence-scored "these are probably the same real-world thing" judgment. (See Assumptions — this is a deliberate scope boundary, not an oversight.)
- **FR-007**: System MUST report, for every evidence-capture plan, which requirements require a fresh capture and which are settled for free because another requirement's capture already covers them.
- **FR-008**: Every Solve-stage call this feature makes MUST use ADR-0023's existing request/response envelope and status taxonomy (`ok | unsat | timeout | backend_error | malformed_response`) unchanged — no new wire shape.
- **FR-009**: A `timeout`, `backend_error`, or `malformed_response` status from the Solve boundary MUST surface to the caller of either capability (soundness check or evidence-capture plan) as a distinct, explicit failure — never silently treated as a pass, an empty plan, or a default outcome.
- **FR-010**: System MUST NOT produce an evidence-capture plan or a soundness result by any means other than the Solve-stage query itself when that query is unavailable (backend not installed/unreachable) — the caller MUST receive an explicit "unavailable" outcome instead.

### Key Entities

- **Declared Rule Set**: a caller-assembled list of requirements said to constitute everything checked under one `rule_set_version`, for the purpose of a soundness check — the input FR-001/FR-003 operate over.
- **Rule-Set Soundness Result**: the outcome of checking one `rule_set_version`'s structural soundness — pass/fail, the rule-set version it applies to, and (if failed) the specific counterexample input that violated exhaustiveness or non-contradiction.
- **Open Requirement**: a requirement (per `lib/decide`'s existing `requirement_kind`) that is not yet satisfied because a fact it needs is missing from the grounded fact store. Two Open Requirements with identical `(entity, attribute)` but non-overlapping validity windows (`asof`/`valid_until`) are distinct for planning purposes — see Edge Cases.
- **Evidence-Capture Plan**: the result of planning across a set of Open Requirements — which facts need fresh capture, which requirements are settled for free by a shared fact, and the total count of fresh captures.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Every rule-set version ever used to produce a real compliance verdict has a recorded, passing structural-soundness result before its first such use — zero verdicts are produced under an unchecked or failed rule-set version, 100% of the time this is tested. *(Measured once a caller enforces FR-003 — see that requirement's scope note; this feature's own test suite proves the result `check_soundness` returns is correct, not that some caller obeys it.)*
- **SC-002**: A rule-set version's soundness is checked at most once per version, regardless of how many verdicts are later produced under it. *(Measured once a caller implements FR-002's cache — see that requirement's scope note.)*
- **SC-003**: For a requirement set where two requirements share an underlying fact, the computed evidence-capture plan always recommends strictly fewer captures than treating each requirement independently would.
- **SC-004**: A Solve-stage timeout, backend crash, or unavailable solver installation is visibly reported as a distinct failure outcome — never mistaken for a pass, an empty/zero-cost plan, or any other status — 100% of the time this is tested.
- **SC-005**: A failed soundness check's counterexample is available at the moment the check fails, not reconstructed later from logs or re-derived by re-running the check differently.

## Assumptions

- **Scope boundary on "same requirement, different wording"**: this feature recognizes two open requirements as settleable by one captured fact only through real, grounded identity (the same `entity`+`attribute` already in `lib/factlog`) — never through a semantic/embedding similarity judgment the way kb_asp_ia's and golden_standards' planners do for their own domains. That kind of fuzzy match is itself an ungrounded claim, and admitting one here would reopen exactly the kind of unprovenanced input the grounding gate exists to keep out of a Decide-stage result. If a real need for fuzzy cross-requirement matching emerges later, it would need its own provenance treatment (e.g. a `Derived`-class fact asserting "these two are the same," itself gated), not a bypass of the gate.
- **Evidence-capture cost model**: v1 minimizes the count of distinct facts captured (uniform cost per capture), not a weighted cost (e.g. "more lines of documentation behind this requirement costs more to go verify," which golden_standards' planner uses). A weighted model is deferred until a real workload shows uniform cost is insufficient — this matches kb_asp_ia's own simplest worked example (two cards settled by one capture is cheaper than two, full stop, no weighting needed to see that).
- **Single-session scope**: the evidence-capture planner operates over one caller-supplied set of open requirements (e.g. one job, one site visit) per call. It is not a standing, cross-job scheduler — a caller wanting a cross-job plan supplies the union of requirements across those jobs as one input set; no new capability is needed to generalize to that case later.
- **Backend selection**: structural-soundness checking and evidence-capture planning are both finite-domain combinatorial problems over `lib/decide`'s existing requirement kinds (`min_clearance`, `required_evidence_present`) — both dispatch to the ASP (Clingo) backend per ADR-0005's existing heuristic, not SMT. ADR-0005's explicit-hint override remains available if a future requirement kind's domain is better suited to SMT.
- **No new capture mechanism**: this feature plans *what* to capture; it does not capture anything itself. Executing the plan (actually recording a new fact) still goes through `lib/factlog`'s existing assertion path unchanged.

