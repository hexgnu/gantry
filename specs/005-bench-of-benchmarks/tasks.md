# Tasks: The Bench of Benchmarks, a Multi-Stage Harness with Failure Attribution

**Input**: Design documents from `/specs/005-bench-of-benchmarks/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/solve-cli-contract.md, quickstart.md (all present)

**Tests**: plan.md's own Testing section and quickstart.md's scenarios require real, checked-in test coverage (not narrative-only) for SC-002's attribution claim. Test tasks are included.

**Organization**: tasks are grouped by user story (US1 = P1/MVP, US2 = P2) per spec.md's priorities.

**Post-`/speckit-analyze` remediation (this session)**: two coverage gaps found by analysis are folded in below rather than tracked separately: T009 (soundness-overlap test for `range_clearance`, FR-002a) and T031/T036 (the Case-authoring-inconsistency fixture + test, spec.md's first Edge Case). `data-model.md`'s `CaseReport` gained an `authoring_errors` field to carry T036's result.

**Post-implementation adversarial review (this session)**: a four-agent parallel review (code-reviewer, security-auditor, prune, verify-by-breaking) against the completed implementation found and fixed, by actual reproduction/mutation: (1) `soundness.lp` never compared `min_clearance`-vs-`range_clearance` declarations over the same scope, confirmed `Sound` on a real contradiction: fixed with two cross-kind rules + a regression test; (2) `lib/decide/solve.ml`'s `.lp`-file lookup resolved from the caller's `Sys.getcwd ()`, letting a caller plant its own `.lp` files and get a silently-wrong plan: fixed by resolving from `Sys.executable_name` instead, confirmed closed by reproducing the original exploit; (3) `report.py`'s `_normalize_plan` used a `frozenset` for `settled_by`, silently collapsing a missing entry that duplicated a surviving one: fixed with a multiset (`Counter`) comparison; (4) `validate_case_consistency` only checked one direction of Case-authoring inconsistency and never validated evidence keys against requirement ids: both gaps closed; (5) `run_case()` omitted `evaluated_at` from each per-requirement Decide call, making every call use a different wall-clock timestamp: fixed by threading `case["evaluated_at"]` through, matching how it was already threaded to the Plan stage; (6) the attribution backward-walk's decide-before-plan ordering was asserted in a comment but untested by any existing fixture (every fixture diverged at only one stage): closed with a new `both_diverge_case.py` fixture + test, confirmed to actually fail under a swapped-order mutation; (7) the `Jsondec` null-handling fix from the original implementation pass was scoped too broadly and silently disabled `lib/mcp`'s `idempotency_key` replay-dedup when a caller sent an explicit `null`: narrowed back to `optional_timestamp` only, with a locked-in regression test in `bin/mcp/fail_closed.t`; (8) `bin/decide-solve` had no `timeout_s` positivity check and no `open_requirements` length cap, the latter a real pre-solver CPU/memory DoS (measured: 4000 entries, 12+ seconds, ~450MB): both now validated at decode time. Not fixed, named instead: the deeper timeout-race between this CLI's subprocess deadline and `clingo`'s own process lifetime (an orphaned solver surviving a hard-killed parent) is a `lib/reasoning_backend`-level architectural gap predating this feature, out of scope for a single review pass.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: different files, no dependency on an incomplete task in this list
- **[Story]**: US1 or US2, for story-phase tasks only

---

## Phase 1: Setup

**Purpose**: scaffolding only, no real logic yet.

- [X] T001 [P] Create `bin/decide-solve/dune` and an empty-but-compiling `bin/decide-solve/main.ml` stub (structure only, per plan.md's Project Structure).
- [X] T002 [P] Create `benchmarks/grounding/cases/__init__.py` (new Python package, empty).
- [X] T003 [P] Create `benchmarks/grounding/tests/fixtures/__init__.py` and an empty `benchmarks/grounding/tests/test_case_attribution.py` (module skeleton, filled in Phase 4).

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: every piece of plumbing both user stories need before either is independently testable: the `Range_clearance` kernel extension, the new `bin/decide-solve` process boundary, and the harness's new `"case"` axis/dataclasses/report-building/run-wiring.

**⚠️ CRITICAL**: no user-story work can begin until this phase is complete.

- [X] T004 Add the `Range_clearance` requirement constructor (`{clause; entity; measured_attribute; min_feet: Core.decimal; max_feet: Core.decimal}`) and its `Decide.evaluate` logic (compliant iff `min_feet <= measured <= max_feet`) to `lib/decide/decide.ml`/`lib/decide/decide.mli` (FR-002a; data-model.md's kernel-changes table).
- [X] T005 [P] Extend `lib/decide/wire.ml`/`lib/decide/wire.mli`'s `requirement_of_json`/`verdict_to_json` to decode/encode the `"range_clearance"` kind, with both `min_feet` and `max_feet` as decimal strings (ADR-0022 discipline, same as the existing `min_feet` field). Depends on T004.
- [X] T006 [P] Extend `Solve.scope_of` in `lib/decide/solve.ml` to translate `Range_clearance` into ASP facts, so `check_soundness` can reason about it too (FR-002a: "supported everywhere `Min_clearance` already is"). Depends on T004.
- [X] T007 Extend `lib/reasoning_backend/decide/soundness.lp`'s overlapping-scope detection rules to cover `range_clearance` scope alongside `min_clearance`. Depends on T006 (the fact predicate shape `scope_of` emits).
- [X] T008 [P] Add `lib/decide/test/test_decide_range_clearance.ml`: boundary cases at 29.9/30.0/36.0/36.1 inches, asserting `compliant`/`non_compliant` on each side of both thresholds. Depends on T004.
- [X] T009 [P] Add `lib/decide/test/test_solve_soundness_range_clearance.ml`: two `Range_clearance` requirements with overlapping `(entity, attribute)` scope and incompatible thresholds, asserting `Solve.check_soundness` returns `Unsound (Overlapping_scope ...)` against real `clingo`: the one part of FR-002a this feature's own Case never exercises at runtime, so it needs its own direct test rather than relying on incidental coverage. Depends on T007.
- [X] T010 Implement `bin/decide-solve/main.ml`: decode one stdin JSON request (`timeout_s`, `open_requirements[]`, each requirement decoded via `Wire.requirement_of_json`), call `Solve.plan_evidence_capture` unchanged, encode the `plan`/failure result to stdout JSON exactly per `contracts/solve-cli-contract.md`. Depends on T005 (range_clearance wire support must exist for an open requirement of that kind to decode).
- [X] T011 [P] Add a cram/integration test for `bin/decide-solve` (e.g. `bin/decide-solve/plan.t`, mirroring `bin/decide/replay.t`'s pattern) exercising: a success case, a `timeout` case, a `backend_error` case (point at a nonexistent `clingo`), and a decode-failure case (missing `open_requirements` key). Depends on T010.
- [X] T012 Add `"case"` to the `Axis` literal in `benchmarks/grounding/models.py` (alongside the existing, unchanged `"infer"`/`"decide"`/`"solve"`, research.md Decision 2).
- [X] T013 Add the `StageOutcome` dataclass to `benchmarks/grounding/models.py` per data-model.md's field table, with `__post_init__` enforcing: `blocked=True` requires non-empty `blocked_reason` and `matched is None` and `expected is None` and `actual is None`; `blocked=False` requires `expected`/`actual` both not `None` and `matched` a real `bool`; `stage == "decide"` requires non-empty `requirement_id`; `stage == "plan"` requires `requirement_id is None`. Depends on T012 (same file, sequential).
- [X] T014 Add the `AttributionResult` dataclass to `benchmarks/grounding/models.py` per data-model.md (`case_id`, `attributed_stage`, `requirement_id`, `expected`, `actual`). Depends on T013 (same file, sequential).
- [X] T015 Add the `CaseReport` dataclass to `benchmarks/grounding/models.py` (`case_id`, `stage_outcomes: list[StageOutcome]`, `attribution: AttributionResult | None`, `authoring_errors: list[str]`). Depends on T014 (same file, sequential).
- [X] T016 Implement `benchmarks/grounding/report.py`: (a) `validate_case_consistency(case) -> list[str]`, catching a Case whose own authored expectations contradict each other (e.g. `expected_decide` marks a requirement already-decided, `compliant`/`non_compliant`, yet `expected_plan` references that same requirement as settled/captured, spec.md's first Edge Case) and returning a non-empty, human-readable error list without altering any other computation; (b) `build_case_report(case, decide_results, plan_result) -> CaseReport`, which calls `validate_case_consistency` first and stores its result in `authoring_errors` (purely additive, never used to pick a side), then with a fixed stage order `["extract", "ground", "decide", "plan"]`: `extract`/`ground` always `blocked=True` with a named reason (FR-008, SC-003); walks `decide` then `plan`, comparing each stage's actual result only against *that stage's own* expected value from the Case (never against the other stage's actual output, research.md Decision 5); `attribution` is the first stage whose `StageOutcome.matched` is `False`, or `None` if every real stage matched. Depends on T012, T013, T014, T015.
- [X] T017 [P] Implement `benchmarks/grounding/conditions/decide_solve_cli.py`: a subprocess wrapper for `bin/decide-solve` (JSON stdin/stdout, timeout handling), mirroring `conditions/decide_kernel.py`'s existing pattern for `bin/decide`. Depends on T010.
- [X] T018 Implement `run_case_axis()` in `benchmarks/grounding/run.py`: load a `Case`, call the real `bin/decide` once per requirement instance for the Decide stage (same subprocess pattern `decide_kernel.py` already uses), derive the open-requirement set from the `cannot_evaluate`-for-missing-evidence subset (FR-004), call `decide_solve_cli` for the Plan stage, construct every `StageOutcome` (including the two always-`blocked` Extract/Ground entries), call `build_case_report`, write `report-case.json`; add `"case"` to `main()`'s `--axis` choices. Depends on T016, T017.

**Checkpoint**: `python run.py --axis case` runs end-to-end (even against a placeholder/empty Case) and produces a `report-case.json` with the right shape. User-story work can now begin.

---

## Phase 3: User Story 1 - A benchmark author runs one real standard through the chained pipeline and sees every stage's own result (Priority: P1) 🎯 MVP

**Goal**: author the real HVAC CITS 115 Case and prove the harness records a distinct, independently-inspectable outcome per stage boundary, with a real (not merely reported) chain from Decide's output into Plan's input.

**Independent Test**: run the harness against the real Case; confirm the report contains a distinct Decide-stage outcome per requirement and a distinct Plan-stage outcome, and that the Plan-stage input is exactly Decide's `cannot_evaluate` subset.

- [X] T019 [US1] In `benchmarks/grounding/cases/hvac_cits_115.py`, translate HVAC.1/HVAC.4 (per vent), HVAC.3 (per unit), and HVAC.6/HVAC.8 (per controller) into `required_evidence_present` `Decide.requirement` instances against `datacenter01.lp`'s real equipment: 3 vents × {HVAC.1, HVAC.4} = 6, 2 units × HVAC.3 = 2, 2 controllers × {HVAC.6, HVAC.8} = 4 (12 instances total).
- [X] T020 [US1] In the same file, translate HVAC.2 into 3 `range_clearance` `Decide.requirement` instances (30–36 inch clearance), one per vent (`intake_vent_a`, `return_vent_a`, `exhaust_vent_b`). Depends on T004 (kind must exist) and T019 (same file).
- [X] T021 [US1] In the same file, hand-author synthesized evidence per requirement in the Case's `evidence` dict: values constructed over the real equipment, since `datacenter01.lp` records no real field observations (spec.md's own Assumption). Depends on T020.
- [X] T022 [US1] In the same file, record `excluded_clauses` for HVAC.5/HVAC.7/HVAC.9 with named reasons (`"process_only, no observables"` / `"needs site-specific IP range, not a fixed constant"` / `"photo-quality, not a grounding concern"`, FR-003). Depends on T021.
- [X] T023 [US1] In the same file, hand-author `expected_decide` verdicts for every in-scope requirement, authored before running any kernel call (FR-017). Depends on T022.
- [X] T024 [US1] In the same file, hand-author `expected_plan` (the expected minimum-cost capture plan), optionally cross-checked once against kb_asp_ia's real `compli plan` output for `datacenter01.lp` under the same synthesized evidence (FR-001's named exception: recorded once, not re-derived per run). Depends on T023.
- [X] T025 [US1] Run `.venv/bin/python run.py --axis case` end-to-end against the real Case; confirm `report-case.json` contains one `StageOutcome` per Decide-stage requirement instance (~15), one Plan-stage `StageOutcome`, two `blocked` Extract/Ground `StageOutcome`s, and an empty `authoring_errors` list (the real Case is internally consistent), never a single merged result (SC-001, quickstart.md Scenario A). Depends on T018, T024.
- [X] T026 [US1] Write `benchmarks/grounding/tests/test_case_chaining.py`, asserting the Plan-stage `StageOutcome.actual`'s open-requirements set equals exactly the Decide-stage requirement ids whose `actual.verdict == "cannot_evaluate"` for missing evidence (quickstart.md Scenario B, acceptance scenario 2). Depends on T025.

**Checkpoint**: User Story 1 fully functional and testable independently: the real Case runs, every stage's outcome is distinctly recorded, and the chain is proven real.

---

## Phase 4: User Story 2 - A reviewer learns which stage actually broke, without re-running anything (Priority: P2)

**Goal**: prove the backward-walk attribution mechanism names the correct first-diverging stage, in both directions, plus the "full agreement," "empty plan," and "inconsistent authoring" edge cases.

**Independent Test**: construct a Case whose known divergence originates at a specific stage; confirm the harness's reported attribution names that exact stage, independent of whether the real HVAC Case (US1) passes cleanly.

- [X] T027 [P] [US2] Construct `benchmarks/grounding/tests/fixtures/decide_divergence_case.py`: a minimal Case with one requirement whose authored `expected_decide` verdict is deliberately wrong relative to what the real kernel computes from the Case's own evidence (quickstart.md Scenario C).
- [X] T028 [P] [US2] Construct `benchmarks/grounding/tests/fixtures/plan_divergence_case.py`: a minimal Case where every `expected_decide` entry matches the real kernel's output, but `expected_plan` is deliberately wrong (quickstart.md Scenario D).
- [X] T029 [P] [US2] Construct `benchmarks/grounding/tests/fixtures/full_agreement_case.py`: a minimal Case where every stage's expected value matches the real kernel/planner output exactly (quickstart.md Scenario E, acceptance scenario 3).
- [X] T030 [P] [US2] Construct `benchmarks/grounding/tests/fixtures/empty_plan_case.py`: a minimal Case with zero open requirements: every requirement already decidable (quickstart.md Scenario G, spec.md edge case).
- [X] T031 [P] [US2] Construct `benchmarks/grounding/tests/fixtures/inconsistent_case.py`: a minimal Case where `expected_decide` marks a requirement already-decided (`non_compliant`) but `expected_plan` nonetheless treats that same requirement as settled/captured: an internally-inconsistent authoring error, not a kernel-divergence case (spec.md's first Edge Case).
- [X] T032 [US2] In `benchmarks/grounding/tests/test_case_attribution.py`, add `test_decide_divergence`: run the Case path against T027's fixture, assert `CaseReport.attribution.attributed_stage == "decide"` naming the specific `requirement_id` and actual-vs-expected verdict (SC-002). Depends on T018, T027.
- [X] T033 [US2] In the same file, add `test_plan_divergence` against T028's fixture, asserting `attributed_stage == "plan"`, confirming Decide's internal self-consistency with the (wrong) Plan expectation does not mask the real divergence (SC-002, spec.md's "internal agreement is not evidence of correctness" edge case). Depends on T032 (same file), T028.
- [X] T034 [US2] In the same file, add `test_full_agreement` against T029's fixture, asserting `CaseReport.attribution is None` and `authoring_errors == []`: agreement at every boundary is recorded as exactly that, never a fabricated placeholder (acceptance scenario 3). Depends on T033 (same file), T029.
- [X] T035 [US2] In the same file, add `test_empty_plan` against T030's fixture, asserting the Plan-stage `StageOutcome` is present, `actual.total_captures == 0`, and `matched` is a real boolean, never omitted because there was "nothing to plan" (spec.md edge case). Depends on T034 (same file), T030.
- [X] T036 [US2] In the same file, add `test_inconsistent_expectations` against T031's fixture, asserting `CaseReport.authoring_errors` is non-empty and names the specific contradiction (which requirement, which two expected values disagree), confirming the harness surfaces a Case-authoring error as exactly that, never silently resolving it in either stage's favor (spec.md's first Edge Case). Depends on T035 (same file), T031, T016.

**Checkpoint**: both user stories independently functional; SC-002 satisfied by real, checked-in constructed-divergence tests, not narrative description alone; all three named edge cases (full agreement, empty plan, inconsistent authoring) have real test coverage.

---

## Phase 5: Polish & Cross-Cutting Concerns

- [X] T037 [P] Update `benchmarks/grounding/README.md`'s "What's incomplete" section: document the new `case` axis (HVAC CITS 115, real Decide→Plan chaining, backward-walk attribution, authoring-consistency checking) and what it still leaves blocked (Extract/Ground stages; `check_soundness` has no CLI boundary).
- [X] T038 [P] Review `specs/005-bench-of-benchmarks/quickstart.md` against the actual implementation and correct any command/path that drifted during build.
- [X] T039 Run `dune build && dune runtest` and `.venv/bin/python -m pytest benchmarks/grounding/tests/` end-to-end; confirm zero regressions in the existing `decide`/`infer`/`solve` axis behavior. Depends on all prior tasks.
- [X] T040 Manually run quickstart.md Scenarios A–G end-to-end as the final verification pass. Depends on T039.

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: no dependencies, starts immediately.
- **Foundational (Phase 2)**: depends on Setup. BLOCKS both user stories.
- **User Story 1 (Phase 3)**: depends on Foundational only. Can start as soon as Phase 2's checkpoint is reached.
- **User Story 2 (Phase 4)**: depends on Foundational only (T018's `run_case_axis`/T016's `build_case_report` path): does **not** depend on US1's real Case (T019–T026), since its fixtures are small, independently-constructed Cases, not the HVAC Case. Can run in parallel with Phase 3 if staffed separately.
- **Polish (Phase 5)**: depends on both user stories being complete.

### Within Foundational (Phase 2)

- T004 is the root: T005, T006, T008 each depend on it directly (not on each other).
- T007 depends on T006 specifically (the ASP fact shape `scope_of` emits); T009 depends on T007.
- T010 depends on T005 (wire support for the kind being planned over).
- T011 depends on T010.
- T012 → T013 → T014 → T015 are sequential (same file, `models.py`).
- T016 depends on all of T012–T015.
- T017 depends on T010 only, independent of the `models.py` chain.
- T018 depends on T016 and T017: the last foundational task.

### Within User Story 1

T019 → T020 → T021 → T022 → T023 → T024 are sequential (same file, `cases/hvac_cits_115.py`). T025 depends on T018 (foundational) and T024. T026 depends on T025.

### Within User Story 2

T027, T028, T029, T030, T031 are independent of each other (five separate fixture files). T032 → T033 → T034 → T035 → T036 are sequential (same file, `test_case_attribution.py`), each additionally depending on its own fixture task.

### Parallel Opportunities

- Setup: T001, T002, T003 all in parallel.
- Foundational: T005 and T006 in parallel (once T004 lands); T008 in parallel with T005–T007; T009 in parallel with T008 once T007 lands; T011 in parallel with the `models.py`/`report.py`/`run.py` chain; T017 in parallel with T012–T016.
- User Story 2: T027, T028, T029, T030, T031 all in parallel (five independent fixture files) before T032–T036 proceed sequentially.
- User Story 1 and User Story 2 can proceed in parallel after the Foundational checkpoint, if staffed separately (US2's fixtures don't need US1's real Case).

---

## Parallel Example: Foundational Phase

```bash
# Once T004 (Range_clearance in decide.ml/.mli) lands:
Task: "Extend lib/decide/wire.ml/.mli for range_clearance decode/encode"
Task: "Extend Solve.scope_of in lib/decide/solve.ml for range_clearance"
Task: "Add lib/decide/test/test_decide_range_clearance.ml boundary tests"
```

## Parallel Example: User Story 2

```bash
# All five fixtures, independent files, no shared dependencies:
Task: "Construct tests/fixtures/decide_divergence_case.py"
Task: "Construct tests/fixtures/plan_divergence_case.py"
Task: "Construct tests/fixtures/full_agreement_case.py"
Task: "Construct tests/fixtures/empty_plan_case.py"
Task: "Construct tests/fixtures/inconsistent_case.py"
```

---

## Implementation Strategy

### MVP First (User Story 1 Only)

1. Complete Phase 1 (Setup) and Phase 2 (Foundational). The latter is the bulk of new kernel/CLI/harness plumbing.
2. Complete Phase 3 (US1): author the real HVAC CITS 115 Case, prove per-stage recording and real chaining.
3. **STOP and VALIDATE**: run quickstart.md Scenarios A and B by hand.
4. This alone satisfies SC-001 and is a demonstrable, real result.

### Incremental Delivery

1. Setup + Foundational → the `case` axis exists and runs (even trivially).
2. Add US1 → real Case, distinct per-stage outcomes, real chaining proven → MVP.
3. Add US2 → attribution proven correct in both directions plus the three named edge cases → SC-002 satisfied.
4. Polish → documentation and regression pass.

---

## Notes

- Extract/Ground stay `blocked` throughout (FR-008/SC-003): no task in this list implements either; that is explicitly out of scope (plan.md Known Gap #4).
- `bin/decide-solve` never exposes `check_soundness` as a CLI (Known Gap #1). T009 tests `check_soundness` directly at the OCaml/`dune runtest` level instead, which is sufficient for FR-002a's claim without adding unused CLI surface.
- Only one real Case (`hvac_cits_115`) is authored; US2's five fixtures are deliberately small and synthetic, not mutations of the real Case, because the real standard's ground truth must never be corrupted to manufacture a test divergence (plan.md Known Gap #2, quickstart.md's own "Known-incomplete" note).
