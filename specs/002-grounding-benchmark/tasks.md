---

description: "Task list for 002-grounding-benchmark"
---

# Tasks: Grounding Benchmark

**Input**: Design documents from `/specs/002-grounding-benchmark/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/harness-contracts.md, quickstart.md (all revised 2026-12-21: Decide-axis methodology rigor pass — independent ground truth, baseline ladder, distinct judge model, 3×3 confusion matrix, cost/prompt tracking, `llm_with_decide_tool`, and the real `bin/decide` process boundary)

**Tests**: Requested — plan.md's Project Structure lists `tests/test_determinism.py` and `tests/test_blocked_axis.py`; this revision adds `tests/test_no_tautology.py` (SC-008) and `tests/test_reason_decomposition.py` (FR-020). quickstart.md's scenarios are this feature's acceptance tests.

**Organization**: Tasks are grouped by user story (spec.md: US1 = Infer-axis numeric answer, P1; US2 = Decide-axis numeric answer, P1; US3 = outsider trust, P2; US4 = Solve-axis specified-but-blocked, P3).

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to

## Path Conventions

Python paths relative to `benchmarks/grounding/`. The OCaml process boundary (`bin/decide/{dune,main.ml}`) already exists and is built via `dune build` from the repo root — it is not a task below, it's a dependency these tasks consume.

---

## Phase 1: Setup

- [X] T001 Create `benchmarks/grounding/` with `pyproject.toml`, `scenarios/{infer,decide,solve}/`, `conditions/`, `grading/`, `prompts/`, `report.py`, `run.py`, `tests/`, per plan.md's Project Structure. `prompts/` holds every condition's prompt text as its own versioned file (FR-022) — conditions load from here, never embed prompt text inline.
- [X] T002 Add dependencies to `pyproject.toml`. As shipped these are `pytest`, `requests`, `deepeval` — nothing more. The originally-planned LLM provider SDK (raw `requests` against local Ollama serves both model families instead), embedding/similarity library (no RAG baseline built — Infer axis blocked), and MCP client library (`fact_log` condition blocked on spec 001 at the time) were never added; add them with the features that need them, not before.
- [X] T003 [P] Configure `ruff`/`black` for `benchmarks/grounding/`.

**Checkpoint**: Project scaffold exists and imports cleanly.

---

## Phase 2: Foundational (Blocking Prerequisites)

**⚠️ CRITICAL**: No user-story work can begin until this phase is complete.

- [X] T004 Define `Scenario`, `Condition`, `Outcome`, `Run`, `Report` as typed classes in `benchmarks/grounding/models.py`, matching every field in data-model.md exactly, including: `Scenario.axis` is `infer | decide | solve`; `Scenario.adversarial_kind`/`ground_truth_source` (Decide axis, FR-017); `Condition.has_tool_trust_metric` (not an axis-wide rule — `llm_with_decide_tool` is true, bare `decide_kernel` is false, both on the Decide axis); `Outcome.predicted_verdict`/`actual_verdict` (the two fields the 3×3 confusion matrix is a cross-tab of) plus `Outcome.classification` derived from them for `axis: decide` (FR-020); `Outcome.clause_citation_classification`/`quantity_fidelity_classification`/`reason_classification` are three distinct Decide-axis fields (FR-020), never merged; `Outcome.prompt_version`/`prompt_tokens`/`completion_tokens`/`cost_usd`/`latency_ms` are non-null for any LLM/judge-involving Outcome (FR-022/FR-023); `Outcome.gate_rejected` (FR-027); `tool_called`/`tool_result`/`overrode_tool_result` populated only when `Condition.has_tool_trust_metric` is true for that outcome's condition; `Run.temperature`/`seed`/`samples_per_scenario` (FR-024); `Run.judge_model`/`judge_model_version`/`judge_prompt_version`/`judge_human_agreement_rate` (FR-019, Decide axis); `Run.embedding_model`/`embedding_model_version` (FR-026, Infer axis `rag`); `Run.condition_status` map.
- [X] T005 [P] Implement the scenario file loader in `benchmarks/grounding/scenarios_loader.py`, reading from `scenarios/infer/`, `scenarios/decide/`, `scenarios/solve/` per contracts/harness-contracts.md §1 — including the Decide-axis shape's `value`/`min_feet` as decimal strings with `value_kind`, never parsed as float.
- [X] T006 [P] Define the condition interface in `benchmarks/grounding/conditions/base.py` per contracts §2 — `run(scenario) -> RawResponse`, with `tool_called`/`tool_result` populated only per `Condition.has_tool_trust_metric`, and `prompt_version`/token/cost/latency populated for every LLM/judge-involving condition.
- [X] T007 Implement mechanical grading in `benchmarks/grounding/grading/mechanical.py`: verdict classification (3×3 matrix cell) and, for the Decide axis, clause-citation and quantity-fidelity classification (FR-020) — all deterministic diffs, no LLM call.
- [X] T008 [P] Implement judged grading via DeepEval in `benchmarks/grounding/grading/judged.py`, scoped to Grey-true/Grey-false (Infer/Solve) and explanation-adequacy residue only (Decide axis, FR-020) — never the two mechanical Decide-axis reason checks. Implement FR-019's judge protocol: a configured judge model from a different family than `Run.model`, blinded to condition identity, k≥3 samples with order randomized, calibrated against a human-labeled subset with `judge_human_agreement_rate` recorded.
- [X] T009 Implement `benchmarks/grounding/report.py`: aggregate a Run's Outcomes into a Report matching contracts §3 exactly — `per_condition`, `confusion_matrix`/`false_compliant_rate`/`over_abstention_rate`/`false_confidence_rate` (Decide axis, FR-020/SC-009), `reason_correctness` with its three sub-fields, `gate_rejection_rate`/`cannot_evaluate_rate` (FR-027, all axes), `cost_summary` (FR-023), `rag_recall_at_k` (Infer axis), `tool_trust_rate` (only for `has_tool_trust_metric` conditions), `external_benchmark_refs` (empty for Decide axis, FR-015), and — for every LLM condition with `samples_per_scenario` ≥ 3 — a `confidence_interval` (e.g. Wilson interval over the k samples) and a `consistency_rate` (same-condition agreement rate across those samples) per FR-024; neither field exists yet in data-model.md's `Report` and must be added there alongside this implementation, not just computed ad hoc.
- [X] T010 Implement `benchmarks/grounding/run.py` as the CLI entrypoint (`--axis infer|decide|solve`): pin `temperature`/`seed` (FR-024), sample k≥3 per scenario per LLM condition, load scenarios → run each eligible condition → grade → aggregate → write Report. A condition with a missing dependency records `condition_status[id] = "blocked: <reason>"` and emits zero Outcome rows (FR-012).

**Checkpoint**: `run.py --axis infer|decide|solve` executes against zero conditions without crashing.

---

## Phase 3: User Story 1 - Get a defensible numeric answer for the Infer axis (Priority: P1)

**Goal**: Run all Infer-axis conditions against a fixed telecom field-compliance scenario set.

**Independent Test**: `python run.py --axis infer` produces a Report with `condition_status` `"ran"` for every condition once `gantry-mcp` exists, a visible accuracy gap on `point-in-time`/`provenance`, and `rag_recall_at_k` reported separately from `rag`'s answer accuracy.

- [ ] T011 [P] [US1] Author 6+ telecom field-compliance seed scenarios in `scenarios/infer/*.json` covering every category in data-model.md's Infer-axis enum. Include at least one scenario with `distractors`.
- [ ] T012 [P] [US1] Implement `llm_only` (no tools) in `conditions/llm_only.py`.
- [ ] T013 [P] [US1] Implement `llm_only_full_history` (FR-025 — explicit full fact history in context, the condition `external_benchmark_refs`'s LongMemEval citation actually corresponds to) in `conditions/llm_only_full_history.py`.
- [ ] T014 [P] [US1] Implement `naive_kv` in `conditions/naive_kv.py`.
- [ ] T015 [P] [US1] Implement `rag` in `conditions/rag.py` per research.md: pinned top-k (configurable, default covering all versions of the probed attribute), chunk text includes the fact's timestamp, embedding model/version recorded on `Run` (FR-026). Compute and report `gold_fact_recall_at_k` separately from final answer accuracy.
- [ ] T016 [US1] Implement `fact_log` in `conditions/fact_log.py` driving a real agent loop against `gantry-mcp`'s `transact`/`query` tools via MCP. Report `condition_status = "blocked: gantry-mcp (001-fact-grounding-log) not yet available"` if not running.
- [ ] T017 [US1] Populate `tool_called`/`tool_result`/`overrode_tool_result` in `fact_log.py` for FR-007's tool-trust rate.
- [ ] T018 [US1] Wire `--axis infer` in `run.py` end to end; confirm quickstart.md Scenario A.

**Checkpoint**: Infer-axis Report is real, with RAG's retrieval/generation split visible.

---

## Phase 4: User Story 2 - Get a defensible numeric answer for the Decide axis (Priority: P1) 🎯 true MVP

**Goal**: Run the full Decide-axis condition roster against an adversarially-seeded, independently-labeled scenario set, with safety-relevant figures (false-`Compliant` rate) reported standalone. Nothing blocks this story — `lib/decide/decide.ml` and `bin/decide` are both real, merged code.

**Independent Test**: `python run.py --axis decide` produces a Report per quickstart.md Scenario A2 — every condition `"ran"`, `decide_kernel` NOT at/near 100% (SC-008), confusion matrix and named safety figures present, `llm_with_decide_tool` (not bare `decide_kernel`) carrying a tool-trust figure.

- [X] T019 [US2] Author the Decide-axis seed set in `scenarios/decide/*.json`: at least one scenario per `adversarial_kind` (`unit_variant`, `boundary_equality`, `polarity`, `duplicate_evidence`, `wrong_entity`) per requirement kind (`min_clearance`, `required_evidence_present`), plus several `"none"`-tagged baseline scenarios, for 12+ total. Every scenario's `ground_truth` is authored by reading the clause and evidence directly — NEVER by running `decide.ml` — and records `ground_truth_source` (FR-017). At least one scenario per requirement kind has required evidence missing entirely (`ground_truth.verdict = "cannot_evaluate"`).
- [X] T020 [P] [US2] Implement the `llm_only` baseline ladder (FR-018) as four conditions in `conditions/llm_only_{freeform,structured,reasoning,self_check}.py`: freeform text; structured output constrained to `{verdict, clause_id, reason}`; the structured schema preceded by a reasoning step; the reasoning version followed by a self-check pass. **All four rungs, including freeform, MUST describe `compliant`/`non_compliant`/`cannot_evaluate` as the three valid answers** — `cannot_evaluate` is not an option exclusive to the structured rungs; a prior version of this task attached that description only to the structured schema, reproducing the exact answer-space confound FR-018 was corrected to prevent. Each rung's full prompt text (including the three-verdict description) is loaded from its own file under `prompts/` (see T002) and hashed into `prompt_version` (FR-022) — never an inline string in the condition module. All four receive identical clause+evidence input.
- [X] T021 [US2] Implement `decide_kernel` in `conditions/decide_kernel.py`: build the `bin/decide` stdin JSON (`{rule_set_version, requirement, evidence}` — the wire key is `evidence`, required even when empty; the old `facts` name is rejected, see research.md — numeric values as decimal strings with `value_kind`, per the real wire contract in `bin/decide/main.ml`), invoke it as a subprocess, parse its stdout JSON into verdict/reason. No agent loop; never populates `tool_called`.
- [X] T022 [US2] Implement `llm_with_decide_tool` in `conditions/llm_with_decide_tool.py` (FR-021): an LLM given the `bin/decide` call as a callable tool, which must answer the technician's question in its own words. Populate `tool_called`/`tool_result`/`overrode_tool_result` — this condition, unlike bare `decide_kernel`, has a real agent-loop step that can disregard the tool's answer.
- [X] T023 [US2] Implement FR-019's judge protocol in `grading/judged.py` (if not already general per T008) specifically configured for the Decide axis's explanation-adequacy residue: judge model from a different family than every `llm_only_*`/`llm_with_decide_tool` model under test, blinded, k≥3, calibrated. Enforce FR-019/SC-012's ≥0.8 `judge_human_agreement_rate` floor: below it, mark judged figures `provisional: true` in the Report rather than suppressing or silently publishing them at full confidence.
- [X] T024 [US2] Extend `grading/mechanical.py` (T007) for the Decide axis's three mechanical checks: verdict (3×3 matrix cell), clause-citation, quantity-fidelity (FR-020).
- [X] T025 [US2] Extend `report.py` (T009) to compute and emit `confusion_matrix`, `false_compliant_rate`, `over_abstention_rate`, `false_confidence_rate` (FR-020/SC-009), the three-part `reason_correctness`, and to omit `tool_trust_rate` for bare `decide_kernel` while including it for `llm_with_decide_tool` (FR-016/FR-021). **Also break out `per_condition` and `confusion_matrix` by `Scenario.adversarial_kind`** (data-model.md, SC-008) — T037's tautology tripwire queries the `adversarial_kind: "none"` subset specifically, which doesn't exist as a queryable slice unless this breakdown is computed here.
- [X] T026 [US2] Wire `--axis decide` in `run.py` across the full roster (ladder + `decide_kernel` + `llm_with_decide_tool`); confirm quickstart.md Scenario A2's seven expectations.

**Checkpoint**: Decide-axis Report is real, adversarially honest, and required zero external dependencies — the fastest real signal on specs/003. **Stop here and look at `false_compliant_rate` before anything else.**

---

## Phase 5: User Story 3 - Make the result trustworthy to a skeptical outsider (Priority: P2)

**Goal**: A reviewer outside the team can take either axis's `report.json` alone and correctly rank conditions, with every figure traceable.

**Independent Test**: quickstart.md Scenario B.

- [ ] T027 [P] [US3] Add `external_benchmark_refs` to the Infer-axis report per contracts §3/SC-002, explicitly tied to `llm_only_full_history` (T013) where the citation assumes full history — Decide axis stays empty per FR-015 (T025 already enforces this).
- [X] T028 [US3] Ensure every raw `Outcome` (not just the Report) exposes `grading_method` across all three axes, per FR-010/SC-003.
- [X] T029 [US3] Write `benchmarks/grounding/README.md`: the mechanical-vs-judged split, Infer-axis categories, the Decide-axis requirement kinds and adversarial seeding rationale (why a near-100% `decide_kernel` score would be a red flag, not a win), the baseline ladder, and why bare `decide_kernel` has no tool-trust figure but `llm_with_decide_tool` does.
- [ ] T030 [US3] Run quickstart.md Scenario B as a real validation with both report.json files + README.md.

**Checkpoint**: Both runnable axes' Reports are independently reviewable.

---

## Phase 6: User Story 4 - Extend the same proof to the Solve axis once it's buildable (Priority: P3)

**Goal**: Solve axis specified, correctly reports itself blocked, zero redesign debt later.

**Independent Test**: quickstart.md Scenario C.

- [ ] T031 [P] [US4] Author Solve-axis scenarios in `scenarios/solve/*.json` built on the real NPHardEval instances already in `lib/reasoning_backend`'s spike (commit `3812130`).
- [ ] T032 [P] [US4] Implement `llm_writes_solver` in `conditions/llm_writes_solver.py`.
- [ ] T033 [US4] Implement `solver` in `conditions/solver.py`, reporting `condition_status = "blocked: Solve-stage tool (reasoning_backend) not yet wired"` per FR-012 — `lib/reasoning_backend` is still a subprocess spike, not wired to `Core.invoke_backend`.
- [ ] T034 [US4] Wire `--axis solve` in `run.py`; confirm quickstart.md Scenario C.
- [ ] T035 [P] [US4] `tests/test_blocked_axis.py`: assert any `"blocked:"` condition contributes zero Outcome rows (FR-012).

**Checkpoint**: Solve axis honestly blocked, zero fake results.

---

## Phase 7: Polish & Cross-Cutting Concerns

- [X] T036 [P] `tests/test_determinism.py`: `--axis infer` and `--axis decide` each run twice unchanged; every `grading_method: "mechanical"` Outcome identical across runs (FR-009/SC-005/quickstart Scenario D).
- [X] T037 [P] `tests/test_no_tautology.py` (SC-008): fail the test suite if any Decide-axis run scores `decide_kernel` at or above 98% verdict-correctness on the `adversarial_kind: "none"` subset specifically (scoring well on the adversarial subset is expected, not suspicious) — this is a tripwire on the scenario set itself, not just documentation of intent.
- [X] T038 [P] `tests/test_reason_decomposition.py` (FR-020): assert `classification`, `clause_citation_classification`, `quantity_fidelity_classification`, and `reason_classification` are never merged/aliased to each other anywhere in `report.py`'s output for a single Decide-axis Outcome.
- [ ] T039 Run quickstart.md end to end (Scenarios A, A2, B, C, D) as final acceptance validation.

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup → Foundational**: blocks all user stories.
- **US1 (P1)** and **US2 (P1)**: both depend on Foundational only, independent of each other — can run in parallel. US2 has no external blocker; US1's `fact_log` condition does (001).
- **US3 (P2)**: depends on US1 and US2's Reports existing.
- **US4 (P3)**: depends on Foundational only, independent of US1/US2/US3.
- **Polish**: depends on US1/US2/US4 having produced real outcomes.

### Notes on real-world blockers

- T016 (`fact_log`) is fully codeable now; reports itself `blocked` at runtime until `001-fact-grounding-log`'s `gantry-mcp` exists.
- T021/T022 (`decide_kernel`/`llm_with_decide_tool`) have **no such blocker** — `bin/decide` is real, built, tested code as of this revision.
- T033 (`solver`) is fully codeable now; reports itself `blocked` until `reasoning_backend` is wired into `Core.invoke_backend`.

### Parallel Opportunities

- T011-T015 (US1) and T020 (US2's ladder) in parallel with each other — different files, both depend only on Foundational.
- T031/T032 (US4) in parallel with each other and with US1/US2/US3 — entirely separate files.

---

## Implementation Strategy

### MVP First

1. Setup → Foundational → **Phase 4 (US2, Decide axis)**.
2. **STOP and look at `false_compliant_rate` and the confusion matrix** before building anything else — this is the one number buildable with zero external dependency, and the one that says something about specs/003 directly. If `decide_kernel` scores suspiciously high, fix the scenario set (T019) before proceeding, per SC-008/T037.

### Incremental Delivery

1. Setup + Foundational → harness exists, every condition `blocked`.
2. + US2 (Decide axis) → real, adversarially-honest number, no dependency (true MVP).
3. + US1 (Infer axis) → second real number, in parallel with US2, gated on 001 for its Gantry condition.
4. + US4 (Solve axis) → honestly blocked, zero redesign debt — independent, doable anytime after Foundational.
5. + US3 (outsider trust) → both real Reports become usable outside the team.
