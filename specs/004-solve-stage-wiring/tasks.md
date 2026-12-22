---

description: "Task list for 004-solve-stage-wiring"
---

# Tasks: Solve-Stage Wiring — Rule-Set Soundness + Evidence-Capture Planning

**Input**: Design documents from `/specs/004-solve-stage-wiring/`

**Status**: implemented and verified this session. `lib/decide/solve.ml`/`.mli`, the two `.lp` programs, both test files, and `bin/spike/decide_solve_demo.ml` all exist and pass against the real `clingo` binary (`dune build && dune runtest` clean across the whole workspace). One real bug was found and fixed along the way, outside this feature's own file set: `lib/reasoning_backend/reasoning_backend.ml`'s `invoke_clingo` doesn't catch `Unix.Unix_error` when the `clingo` binary genuinely can't be exec'd (no process starts, so its own exit-code dispatch never sees this case) — fixed defensively in `lib/decide/solve.ml`'s own boundary instead of editing that file directly, since it was under active concurrent development this session. `GANTRY_CLINGO_PATH` must be set explicitly in this sandbox for bare `clingo` PATH lookup to resolve via `Unix.create_process` — an environment quirk, not a bug in this feature's code.

**Organization**: Grouped by user story (spec.md: US1 = rule-set structural soundness, P1; US2 = minimum-cost evidence-capture planning, P2).

**Load-bearing context carried from plan.md/research.md — read before starting T006+**: "structural soundness" here means soundness of a **declared rule set** (a caller-supplied `Decide.requirement list`), not of `decide.ml`'s own pattern-match branches — checking the latter would be provably vacuous (OCaml's own exhaustiveness checker already guarantees it). Every US1 task below checks the declared-set reading; do not reinterpret it back toward the kernel's branches.

---

## Phase 1: Setup

- [X] T001 Add `reasoning_backend` to the `libraries` stanza in `lib/decide/dune` (currently `(libraries core)` only — plan.md's Technical Context).
- [X] T002 [P] Create `lib/reasoning_backend/decide/` directory to hold the two new static `.lp` programs (`soundness.lp`, `evidence_plan.lp`), matching the existing `lib/reasoning_backend/spike/` convention for checked-in ASP source.
- [X] T003 [P] Create `lib/decide/solve.mli` with the exact type/function signatures from `contracts/solve-module-contract.md` (`contradiction`, `soundness_result`, `open_requirement`, `plan`, `check_soundness`, `plan_evidence_capture`) — signatures only, no implementation yet; this is what T008/T015 implement against.

**Checkpoint**: `dune build` succeeds with `solve.mli` present and empty-bodied (or stubbed with `failwith "TODO"`) — confirms the dependency wiring (T001) is correct before any real logic is written.

---

## Phase 2: Foundational (Blocking Prerequisites)

**⚠️ CRITICAL**: both user stories call through this shared plumbing — neither can be implemented correctly without it.

- [X] T004 In `lib/decide/solve.ml`, implement the shared "assemble facts + static program into one temp file, call `Reasoning_backend.run_clingo` unchanged, return its raw `status`" helper (research.md Decision 2). This is the one place either capability talks to `run_clingo` — US1/US2 tasks build their own fact-translation and response-parsing on top of this, not a second copy of it.
- [X] T005 [P] In `lib/decide/solve.ml`, implement the decimal-to-ASP-term encoding helper: `Core.decimal -> string`, reusing `Core.string_of_decimal` exactly, never converting through OCaml `float` (research.md Decision 3, ADR-0022). Used by both T007 (soundness facts) and T015 (plan facts) wherever a `requirement`'s numeric parameter (e.g. `min_feet`) needs to appear in generated ASP source.
- [X] T006 [P] In `lib/decide/solve.ml`, implement the shared result-unwrapping convention from `contracts/solve-module-contract.md`: both `check_soundness` and `plan_evidence_capture` return `(result, Reasoning_backend.status) result` where the `Ok` branch's `status` is never `Ok_result` (data-model.md's Solve Failure entity) — write this as one small shared function (e.g. `require_ok_result : Reasoning_backend.status -> (Reasoning_backend.status, Reasoning_backend.status) result`, returning `Error` for `Unsat`/`Timeout`/`Backend_error`/`Malformed_response` and `Ok` only for `Ok_result`), not duplicated inline in both capabilities.

**Checkpoint**: `lib/decide/solve.ml` has real, tested-in-isolation plumbing (T004-T006); no ASP program or fact translation specific to either story exists yet.

---

## Phase 3: User Story 1 - A rule-set author learns their rule set is unsound before it ever produces a real verdict (Priority: P1) 🎯 MVP

**Goal**: `check_soundness : rule_set_version:string -> Decide.requirement list -> timeout_s:int -> (soundness_result, Reasoning_backend.status) result`, real, against real `clingo`.

**Independent Test**: runnable via `bin/spike/decide_solve_demo.exe -- soundness-sound` / `-- soundness-unsound` (quickstart.md Scenarios A/B) with no dependency on US2's planning capability existing.

### Implementation for User Story 1

- [X] T007 [P] [US1] In `lib/decide/solve.ml`, implement declared-rule-set → ASP fact translation: one `requirement("<clause>", "<entity>", "<attribute>", "<param>")`-shaped fact per declared `Decide.requirement`, using T005's decimal encoding for `min_feet` and a literal `"true"`/`"n/a"`-style placeholder for `Required_evidence_present` (which has no numeric parameter) — exact fact predicate/arity is an implementation choice, but it MUST be driven entirely by `requirement`'s existing fields (no new fields invented on `requirement` itself).
- [X] T008 [US1] Write `lib/reasoning_backend/decide/soundness.lp`: ASP rules detecting (a) two facts sharing the same clause-id term with differing parameter terms (`Duplicate_clause`), and (b) two facts with different clause-ids but identical `(entity, attribute)` scope and parameters that would produce different outcomes for some reachable evidence value (`Overlapping_scope`) — per data-model.md's `contradiction` entity. Depends on T007's fact shape being settled first.
- [X] T009 [US1] Implement `Decide.Solve.check_soundness` in `lib/decide/solve.ml`/`.mli`: wires T007 (facts) + T008 (`soundness.lp`) through T004 (temp-file assembly) and T006 (result-unwrapping), then parses `Ok_result.atoms` back into `Sound` or `Unsound contradiction` with the specific clause/params/entity/attribute populated from the matched atoms (FR-004 — never just a pass/fail bit).
- [X] T009b [P] [US1] A rule set with no reachable inputs for its requirement kind (e.g. an empty declared list, or one requirement kind with zero declared instances) still returns a definite `Ok Sound` or `Ok (Unsound ...)`, never a vacuous/undefined result (spec.md Edge Cases #1).
- [X] T014 [P] [US1] `bin/spike/decide_solve_demo.ml`: `soundness-sound` and `soundness-unsound` subcommands per quickstart.md Scenarios A/B, printing the full `soundness_result` (including any `contradiction`) the way `decide_demo.ml` already prints verdicts.

### Tests for User Story 1

> Written per this project's established practice (003's `test_decide.ml` was verified by mutation, not just presence) — confirm each test actually fails against a deliberately-broken `check_soundness` before trusting it passes against the real one.

- [X] T010 [P] [US1] `lib/decide/test/test_solve_soundness.ml` (`dune runtest`): a declared set of two `Min_clearance` requirements on different clauses/attributes → `Ok Sound` (acceptance scenario 1).
- [X] T011 [US1] Same test file: a declared set with two requirements sharing clause id `"1.1 HVAC clearance"` but `min_feet = 5.0` vs. `min_feet = 6.0` → `Ok (Unsound (Duplicate_clause { clause = "1.1 HVAC clearance"; conflicting_params = [...] }))`, asserting the exact counterexample fields, not just that `Unsound` was returned (acceptance scenario 2).
- [X] T012 [US1] Same test file: a declared set with two different clause ids sharing `(entity, attribute)` scope with incompatible logic → `Ok (Unsound (Overlapping_scope { clause_a; clause_b; entity; attribute }))`, asserting all four fields.
- [X] T013 [US1] Same test file: point `check_soundness` at a nonexistent/unreachable `clingo` (e.g. via a wrapped `PATH`) → `Error Backend_error` (or `Error Timeout`, depending on how the failure manifests) — never `Ok Sound` (acceptance scenario 4, SC-004). Verify by mutation: temporarily make `require_ok_result` (T006) treat `Backend_error` as success, confirm this test catches it.

**Checkpoint**: User Story 1 is fully functional and testable independently — `dune runtest` covers all four of its acceptance scenarios (1, 2, 4 directly; 3/caching is explicitly not testable at this layer, see Phase 6).

---

## Phase 4: User Story 2 - A caller learns the cheapest way to close out every open requirement on a job (Priority: P2)

**Goal**: `plan_evidence_capture : open_requirement list -> timeout_s:int -> (plan, Reasoning_backend.status) result`, real, against real `clingo`.

**Independent Test**: runnable via `bin/spike/decide_solve_demo.exe -- plan-independent` / `-- plan-shared-fact` / `-- plan-timeout` (quickstart.md Scenarios E/F/G), with no dependency on US1's soundness capability existing — shares only the Phase 2 plumbing.

### Implementation for User Story 2

- [X] T015 [P] [US2] In `lib/decide/solve.ml`, implement open-requirement-set → ASP fact translation: one `open_requirement("<id>", "<entity>", "<attribute>", "<asof>", "<valid_until-or-none>")` fact per `open_requirement` value (data-model.md, including its `valid_window` field) — the `(entity, attribute)` pair plus window-overlap is the only thing the planner's equivalence check reads (research.md Decision 4 / spec.md FR-006), so this translation must not carry any fuzzy-similarity signal into the fact base, and must not drop the window fields (spec.md Edge Cases #2 / data-model.md's Open Requirement equivalence rule).
- [X] T016 [US2] Write `lib/reasoning_backend/decide/evidence_plan.lp`: ASP rules for minimum-cost set cover over `open_requirement` facts — every requirement settled by exactly one capture of its own `(entity, attribute)`, or a capture shared with another requirement at the identical `(entity, attribute)` **only when their windows overlap**; two requirements sharing `(entity, attribute)` with disjoint windows are two separate captures, never merged. `#minimize` the count of distinct captures (uniform unit cost per plan.md's Assumption/Known Gap #4 — no weighting).
- [X] T017 [US2] Implement `Decide.Solve.plan_evidence_capture` in `lib/decide/solve.ml`/`.mli`: wires T015 (facts) + T016 (`evidence_plan.lp`) through T004/T006, parses `Ok_result.atoms` back into `captures`/`settled_by`/`total_captures` (data-model.md's validation rules: every input `open_requirement` is a key in `settled_by`; every `settled_by` value appears in `captures`).
- [X] T017b [P] [US2] An already-fully-satisfied requirement handed to the planner (i.e. not a real `Open Requirement` by construction — `find_value` would return `Ok`, not `Error Absent`) is the caller's error to avoid constructing in the first place; add a one-line note in `solve.mli`'s doc comment stating this precondition explicitly, since nothing in this feature's types prevents a caller from misconstructing one (spec.md Edge Cases #3 — covered by construction, not by a runtime check).
- [X] T022 [P] [US2] `bin/spike/decide_solve_demo.ml`: `plan-independent`, `plan-shared-fact`, `plan-timeout` subcommands per quickstart.md Scenarios E/F/G, printing the full `plan` (captures, settled_by, total_captures).

### Tests for User Story 2

- [X] T018 [P] [US2] `lib/decide/test/test_solve_plan.ml` (`dune runtest`): three open requirements with distinct `(entity, attribute)` pairs → `total_captures = 3`, each settled by its own capture (acceptance scenario 1).
- [X] T019 [US2] Same test file: two open requirements that both resolve to `("job_7", "measured_clearance_ft")` with overlapping windows → `total_captures = 1`, both appear in `settled_by` mapped to that one capture (acceptance scenario 2, SC-003 — this is the direct proof that Gantry now does the thing kb_asp_ia/golden_standards already do).
- [X] T019b [US2] Same test file, two adversarial cases: (a) two open requirements sharing `("job_7", "measured_clearance_ft")` but with disjoint `valid_window`s → `total_captures = 2`, never merged (spec.md Edge Cases #2 / FR-006's window half); (b) two open requirements with *similar but not identical* attribute names (e.g. `"measured_clearance_ft"` vs. `"measured_clearance_feet"`) → `total_captures = 2`, proving no fuzzy/near-miss matching occurs (FR-006's identity half). Verify both by mutation: temporarily loosen the equivalence check in T016's `.lp` rules (e.g. drop the window-overlap condition, or substring-match attribute names) and confirm these cases catch it.
- [X] T020 [US2] Same test file: a deliberately tiny `timeout_s` against a large synthetic open-requirement set → `Error Timeout`, never a partial/guessed plan (acceptance scenario 3, SC-004).
- [X] T021 [US2] Same test file: Solve backend unavailable (same technique as T013) → `Error Backend_error`, never a plan computed by any other means (acceptance scenario 4, FR-010).

**Checkpoint**: User Stories 1 AND 2 both work independently, sharing only Phase 2's plumbing.

---

## Phase 5: Deliberately not tasked (plan.md's Known Gaps, named not silently omitted)

- **Caching the soundness result per `rule_set_version` (ADR-0022, acceptance scenario 3)** — a caller-side concern; `lib/decide`/`lib/reasoning_backend` stay stateless on purpose (plan.md Known Gap #1). No task here; revisit once a real caller (Phase 6 of the broader roadmap discussed in this session — a `bin/decide`/MCP-facing integration) exists to size the cache against.
- **`bin/decide`/MCP surface for either capability (Known Gap #2)** — not this feature's job; both ship as library functions + a spike demo, matching how `decide.ml` itself shipped before `bin/decide` wrapped it.
- **A general rule-authoring/decision-table language (Known Gap #3)** — this feature's `requirement list`/`open_requirement list` representations are intentionally the minimum each use case needs, not a preview of GSL.
- **Weighted evidence-capture cost (Known Gap #4)** — uniform unit cost only; revisit if a real workload shows this insufficient.

---

## Phase 6: Polish

- [X] T023 Run every quickstart.md scenario (A, B, D, E, F, G) end to end and record actual output against the documented "Expect" blocks; update quickstart.md if real `clingo` output shape differs from what was anticipated during planning. Scenario C is correctly not run (plan.md Known Gap #1 — not independently testable at this layer).
- [X] T024 [P] Add a code comment at the top of `lib/decide/solve.ml` recording the Phase 0 research finding (checking bare match-exhaustiveness would be vacuous; this module checks declared-rule-set-level contradictions instead) — so a future reader doesn't "fix" this back toward the literal, vacuous reading of ADR-0017.
- [X] T025 `dune build && dune runtest` clean across the whole workspace — confirm the new `decide -> reasoning_backend` dependency causes no regression in `lib/decide/test/test_decide.ml` or `test_decide_qcheck.ml`.

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: no dependencies.
- **Foundational (Phase 2)**: depends on Setup — BLOCKS both user stories (both call T004/T005/T006).
- **User Story 1 (Phase 3)**: depends on Foundational only. Independent of US2.
- **User Story 2 (Phase 4)**: depends on Foundational only. Independent of US1 — T015-T022 touch none of T007-T014's files.
- **Polish (Phase 6)**: depends on both user stories being complete (T023 exercises every scenario).

### Within Each User Story

- Fact translation (T007/T015) before the `.lp` program that consumes that fact shape (T008/T016) — the program's predicate names must match what the translation emits.
- The `.lp` program before the `check_soundness`/`plan_evidence_capture` implementation that invokes it (T009/T017).
- Tests T010-T013 / T018-T021 depend on T009 / T017 existing to call — write them immediately after per this project's "verify by mutation" practice, not deferred to the end.

### Parallel Opportunities

- T002/T003 (Setup) in parallel.
- T005/T006 (Foundational) in parallel with each other, both depend on T004 existing first (they're called by it, but can be stubbed/tested in isolation before T004's wiring is finished — mark [P] on the basis of "different concern, same file" is acceptable here since they're small, independently-reasoned-about functions in one file).
- Once Phase 2 is done: **US1 (T007-T014, plus T009b) and US2 (T015-T022, plus T017b/T019b) can proceed fully in parallel** — different `.lp` files, different test files, same shared plumbing already built.
- T010 and the sound-case assertions can run in parallel with T011/T012's unsound-case assertions once T009 exists (different test cases, same file — parallelize by developer, not by tooling, if working solo run sequentially).

---

## Parallel Example: Once Phase 2 completes

```bash
# Two independent tracks, no shared files:
Track A (US1): T007 -> T008 -> {T009, T009b} -> {T010, T011, T012, T013} -> T014
Track B (US2): T015 -> T016 -> {T017, T017b} -> {T018, T019, T019b, T020, T021} -> T022
```

---

## Implementation Strategy

### MVP First (User Story 1 Only)

1. Complete Phase 1 (Setup) + Phase 2 (Foundational).
2. Complete Phase 3 (US1) — `check_soundness` real and tested against real `clingo`, including its fail-closed case.
3. **STOP and VALIDATE**: run quickstart.md Scenarios A/B/D. This alone makes ADR-0017's soundness gate real for the first time in this repo — ship/demo here if US2 isn't needed yet.

### Incremental Delivery

1. Setup + Foundational → shared plumbing ready.
2. US1 → validate independently (quickstart A/B/D) → this is the MVP.
3. US2 → validate independently (quickstart E/F/G) → the generalization proof (Gantry now does what kb_asp_ia/golden_standards already do).
4. Polish (T023-T025) → full quickstart pass + regression confirmation.

## Notes

- No `[Story]` label on Phase 1/2/5/6 tasks, per the format rules — only Phase 3/4 tasks carry `[US1]`/`[US2]`.
- Tests are included (not optional) because this project's established practice treats "verified by mutation" as the actual bar for "done," not merely "code exists" — consistent with 001/002/003's own tasks.md.
- Commit after each checkpoint, not after every individual task, matching this session's established git discipline (review and commit per logical group).
