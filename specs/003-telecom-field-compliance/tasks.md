---

description: "Task list for 003-telecom-field-compliance"
---

# Tasks: Telecom Field Compliance — Grounded Evidence Evaluation

**Input**: Design documents from `/specs/003-telecom-field-compliance/`

**Unusual starting state, named up front**: unlike 001/002, most of this feature's real work already happened — by hand, before any speckit planning — earlier in this session. `lib/core`, `lib/decide`, `bin/decide` are real, built, and verified (including two adversarial regression cases this session found and fixed: entity-blind lookup, first-wins conflict resolution). This tasks.md reflects that: completed work is marked `[X]` with the evidence that it's actually done, not a plan to do it; the few genuinely open tasks are the honest gaps plan.md's Known Gaps section already named. Several things spec.md/plan.md explicitly say NOT to build yet (structural-soundness check, MCP surface, data-driven rule loading) are listed as deliberately-not-tasked, not silently omitted.

**Organization**: Grouped by user story (spec.md: US1 = evaluate one requirement, P1; US2 = re-evaluate on new evidence, P1; US3 = solver-backed choice among valid satisfactions, P3 — explicitly not built).

---

## Phase 1: Setup — already complete

- [X] T001 `lib/core`, `lib/decide`, `bin/decide`, `bin/spike` scaffolded per ADR-0021's dune workspace layout. No new structure needed (plan.md's Structure Decision).
- [X] T002 Zero new dependencies in `lib/core`/`lib/decide`; `unix`+`yojson` only in `bin/decide`, confined to the one library ADR-0021 permits a wire-format dependency in (research.md's Language and dependency footprint decision).
- [X] T003 `-warn-error +8` set on every relevant dune file (`lib/core`, `lib/decide`, `bin/decide`, `bin/spike`).

**Checkpoint**: Verified by `dune build` succeeding clean (confirmed this session).

---

## Phase 2: Foundational — already complete

- [X] T004 `Core.ground`/`Core.is_current` implemented as the only constructors of `grounded term`/`proof_of_currency`, both abstract in `core.mli` — verified this session by grepping for `Fact {`/`Core.Fact`/`Obj.magic` outside `core.ml`: none found, no backdoor.
- [X] T005 `Core.value` (`Str`/`Num`/`Bool`) and `Core.decimal` (mantissa/scale, exact, zero-float per ADR-0022) implemented in `lib/core/core.ml`.
- [X] T006 `Decide.evidence = (Core.grounded Core.term * Core.proof_of_currency) list` implemented — an ungrounded or stale fact cannot type-check as evaluation input (lib/decide/decide.mli).
- [X] T007 `Decide.verdict` implemented as one envelope record (`clause`/`rule_set_version`/`evaluated_at`) wrapping an `outcome` variant (`Compliant | Non_compliant of {reason} | Cannot_evaluate of {reason}`) — collapsed from three field-duplicating constructors this session.
- [X] T008 `bin/decide/main.ml` implemented: fail-closed stdin-JSON → `Decide.evaluate` → stdout-JSON, per `contracts/decide-cli-contract.md`. Every required field is validated explicitly; no silent defaults anywhere (this session's fix for a real prior bug: a malformed boolean/missing clause/mis-keyed evidence field previously produced a confident, fabricated verdict instead of a decode error).

**Checkpoint**: Verified by `bin/spike/main.ml` and the quickstart.md Scenario B subprocess call, both run this session with expected output.

---

## Phase 3: User Story 1 - Evaluate whether captured evidence satisfies one requirement (Priority: P1) 🎯 MVP — already complete, one real gap remains

**Goal**: `requirement + grounded evidence -> Compliant | Non_compliant(reason) | Cannot_evaluate(reason)`, correctly, including under adversarial input.

- [X] T009 [US1] `Min_clearance`/`Required_evidence_present` implemented, both entity-AND-attribute-scoped (not attribute-only — a real bug found and fixed this session), both parameterized (not hardcoded) consistently with each other.
- [X] T010 [US1] Conflicting evidence for the same `(entity, attribute)` returns `Cannot_evaluate`, never "first one wins" (a real bug found and fixed this session, regression-covered by `bin/spike/decide_demo.ml` case 6).
- [X] T011 [US1] Evidence for the wrong entity is correctly ignored, never satisfies the requirement (a real bug found and fixed this session, regression-covered by case 5).
- [X] T012 [US1] Grounding failures (missing field) are routed to review and never silently proceed, verified by `bin/spike/decide_demo.ml` case 4 and `bin/spike/main.ml`.
- [ ] T013 [US1] **Real gap, not yet done**: wire `bin/spike/main.ml`'s and `bin/spike/decide_demo.ml`'s six cases (especially the two adversarial regressions, T010/T011) into `dune runtest` as real, CI-runnable tests — not hand-run demos whose output is eyeballed. research.md's own Testing strategy section names this as the recommended next step; nothing currently stops the two adversarial fixes from silently regressing if `decide.ml` changes, since they only live in a manually-invoked executable.
- [ ] T013b [US1/US2] **Real gap found this analysis pass, not yet done**: FR-009 requires a diff between two evaluations of the same requirement to be classified as fact-driven, rule-set-version-driven, or expiry-driven, and states these "MUST NOT be conflated." Nothing anywhere does this classification — `Decide.evaluate` is single-shot and stateless by design (plan.md's Storage section), and quickstart.md Scenario C's "the verdict flipped"/"didn't flip" observations are eyeballed by a human reading two JSON outputs, not something a caller (e.g. a future technician-facing UI) can rely on programmatically. Add a comparison function taking both calls' `(verdict, evidence, rule_set_version, evaluated_at)` and classifying the cause: `rule_set_version` differs → rule-set-driven; same `rule_set_version` and same evidence content but a fact that was current at the first `evaluated_at` is stale by the second → expiry-driven; otherwise → fact-driven. This is a pure comparison over two already-produced calls' inputs/outputs, not a new persistence/stateful requirement — it doesn't depend on spec 001 the way US2's AC3 does, since the caller already has both evidence sets in hand (it's the one re-passing them).

**Checkpoint**: User Story 1 is real today for every case except T013's test-formalization gap.

---

## Phase 4: User Story 2 - Verdict changes correctly when new evidence is captured (Priority: P1) — already complete for what's testable without spec 001

**Goal**: Re-evaluating with updated evidence correctly changes (or doesn't change) the verdict.

- [X] T014 [US2] Re-invoking `Decide.evaluate`/`bin/decide` with changed evidence correctly flips the verdict (quickstart.md Scenario C, steps 1-2 — run this session: `non_compliant` → `compliant` when the measured value changes).
- [X] T015 [US2] An irrelevant new fact does not spuriously change the verdict (quickstart.md Scenario C, step 3 — run this session, confirmed no-change).
- **Not independently testable yet**: Acceptance Scenario 3 (supersession semantics for a corrected value — "the latest value wins") depends on `specs/001-fact-grounding-log`'s fact-log supersession behavior, which isn't running code. Today "the latest value" is whatever the caller chooses to include in `evidence`, not something `Decide.evaluate` derives itself. **No task is created for this** — it's a dependency on a different feature existing, not work this feature can do in isolation (plan.md's Known Gaps #5).

**Checkpoint**: User Story 2 is real today for everything that doesn't require spec 001.

---

## Phase 5: User Story 3 - Resolve a requirement with more than one valid way to be satisfied (Priority: P3) — correctly not built

**No tasks.** Per spec.md's own framing (and quickstart.md Scenario D, confirmed by inspection this session: `lib/decide` has exactly two `requirement` constructors, no reasoning-backend/solver call anywhere): this story only has a reason to exist once real historical data surfaces a genuine combinatorial-choice case, and none has yet. Building it now would repeat the exact over-engineering mistake this session's own standing principle names (formal-methods infrastructure before a validated need). **This is the correct state, not a gap to close.**

---

## Phase 6: Deliberately not tasked yet (plan.md's Known Gaps, named not silently omitted)

These are real, named shortfalls against ADRs this feature depends on — but each is blocked on something outside this feature's own control, or would be speculative infrastructure against zero real content. Per this session's Complexity Tracking, building any of them now would be premature, not thorough:

- **ADR-0017's structural-soundness check** — blocked on (a) real multi-row compliance rule content to check (today's two independent requirement kinds have no rows that can overlap or contradict) and (b) `lib/reasoning_backend` wired into `Core.invoke_backend`, which doesn't exist. Building a check against vacuous content would be worse than the current honest absence (research.md).
- **Data-driven Compliance Rule Set** (replacing the two hardcoded OCaml variants) — blocked on real partner rule-set content arriving (spec.md's Assumptions).
- **`rule_set_version` as a real content hash (ADR-0022)** — trivial once the above exists; not worth building the hashing machinery before there's content to hash.
- **MCP surface (ADR-0020)** — `lib/mcp` stays a stub until a second real caller justifies it; `specs/001-fact-grounding-log/research.md`'s TypeScript shim pattern is the planned fix, shared infrastructure, not duplicated here.
- **Persistence / real fact-log integration** — depends on `specs/001-fact-grounding-log` existing as running code.
- **`DecideApproved` phantom-typing for `verdict` (ADR-0019)** — the same category of gap `core.mli` already closed for `Fact`, not yet closed here, because the phase doesn't exist in `lib/core`. Low cost to add once `ReasoningCandidate`/`invoke_backend` exist and there's a real reason to; not blocking today's correctness.

---

## Phase 7: Polish (the one real near-term task beyond T013)

- [ ] T016 [P] Add property-based tests (e.g. `qcheck`) over `Decide.evaluate`'s boundary cases (exact-equality clearance, conflicting evidence, wrong entity, unparseable/missing values) once T013's `dune runtest` wiring exists — research.md's Testing strategy names this as the recommended follow-up to T013, not a replacement for it.
- [ ] T017 Once real historical validation data arrives (SC-001/SC-002/SC-005, still open per spec.md's own Assumptions), re-run quickstart.md's scenarios against it and record the three-way disposition SC-001 requires (match / named rule-gap / partner's own historical non-compliance). Separately, also run SC-004's distinct mechanical check against that same data: scan for two or more cases with *identical* grounded evidence for the same requirement that recorded *different* compliant determinations — if even one is found, that's the signal (per FR-006) to scope User Story 3 in; this is its own specific query against the historical data, not folded into SC-001's three-way disposition. Neither check is actionable until that data exists, tracked here so neither is forgotten once it does.

---

## Dependencies & Execution Order

- Phases 1-2 (Setup/Foundational): done, verified.
- Phase 3 (US1): done except T013, which should happen before T016 (can't property-test what isn't in a test runner yet).
- Phase 4 (US2): done for everything in this feature's control; the one remaining acceptance scenario is a cross-feature dependency on 001, not a task here.
- Phase 5 (US3): correctly empty.
- Phase 6: explicitly not tasks — tracked as named dependencies/deferrals, re-visit when their blockers clear.
- Phase 7: T013 → T016; T017 whenever its external dependency (real data) arrives.

## Implementation Strategy

**There is no MVP-to-build here — the MVP is already built and verified.** The only thing actually left to *do* right now is T013 (formalize the existing spike demos as real, regression-proof tests), optionally followed by T016. Everything else in this document is either already done, correctly not built (US3), or blocked on a dependency outside this feature (US2's AC3, Phase 6's five items, T017).
