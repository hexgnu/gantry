# Phase 0 Research: Grounding Benchmark

## Harness language/ecosystem

**Decision**: Python 3.11+ with pytest, as a separate project (`benchmarks/grounding/`) outside the OCaml dune workspace.

**Rationale**: DeepEval is pytest-native and Python-only; the broader LLM-eval ecosystem (provider SDKs, embedding libraries for the RAG baseline, the published reference implementations for LongMemEval/NPHardEval-style scenario generation) lives in Python. [ADR-0002](../../docs/adr/0002-rust-as-primary-language.md)'s Rust mandate is scoped to the core product engine, not internal eval tooling — see Constitution Check in plan.md.

**Alternatives considered**: A Rust-native harness — rejected; it would mean re-implementing grading/CI-gate machinery DeepEval already provides, in an ecosystem with a much thinner set of eval libraries, for tooling that never ships to a customer and has no latency requirement.

## Grading library for the Grey band

**Decision**: DeepEval, used only for outcomes with no directly checkable ground truth (Grey-true/Grey-false). True/False classification is a deterministic diff against the EAVT log's `as_of` state (Infer axis) or the solver's own feasibility/optimality certificate (Solve axis, future) — never an LLM call.

**Rationale**: Matches FR-002/FR-009 — the mechanically-gradable majority of outcomes must be judge-free and reproducible; DeepEval's job is deliberately narrowed to the minority slice where that's not possible (e.g., "is this a reasonable inference from known facts" has no exact-match answer). DeepEval is pytest-native (fits the Testing choice above), ships a dedicated hallucination metric, and is built to function as a CI gate.

**Alternatives considered**: Ragas — rejected again, as in the prior fact-grounding research round; its faithfulness metric is scoped to "did the answer stick to retrieved context," not "is this a reasonable inference beyond directly grounded fact," a different question. TruLens — more tracing/observability-oriented, less suited to a batch benchmark run that produces one Report per Run. A fully bespoke judge pipeline — rejected per FR-005 (reuse an existing, independently-maintained library).

## Scenario design basis (Infer axis)

**Decision**: Adapt LongMemEval's five task categories (information extraction, multi-session reasoning, temporal reasoning, knowledge updates, abstention) into synthetic telecom field-compliance scenarios with programmatically generated, known ground truth — not LongMemEval's released dataset itself.

**Rationale**: Satisfies FR-004 (build on an existing published benchmark's task design, so results are discussable in the same terms as that external benchmark) while satisfying FR-008 (telecom field-compliance domain only, per ADR-0024) and the spec's synthetic/known-ground-truth assumption. LongMemEval's actual dataset is general-chat-assistant conversation data — not telecom-domain, and not exercising the EAVT log's `as_of`/provenance capabilities, which are the entire point of what Gantry's condition needs to be tested on.

**Alternatives considered**: Using LongMemEval's released dataset directly — rejected for the reasons above; it would test something adjacent to, but not actually, Gantry's differentiator.

## Scenario design basis (Decide axis)

**Decision**: Build Decide-axis scenarios directly on specs/003's own real requirement kinds — a numeric-threshold clause (`Min_clearance`) and an evidence-presence clause (`Required_evidence_present`), per `lib/decide/decide.ml` — rather than adapting an external published benchmark's task categories.

**Rationale**: No independently-published benchmark exists for "does grounded evidence satisfy a compliance requirement, with a cited reason" — this isn't a task shape LongMemEval, NPHardEval, or similar general-purpose benchmarks cover. FR-015 names this as a deliberate, explicit exception to FR-004 rather than forcing a poor-fit external benchmark onto this axis or silently skipping the requirement. The task *shape* (clause id, numeric threshold or evidence-presence check) comes from specs/003's own requirement kinds — but per FR-017 (added in the 2026-12-21 cross-spec consistency review, correcting this section's prior framing), the **ground-truth labels** for each scenario MUST NOT come from running `lib/decide/decide.ml` itself. The prior version of this decision said the benchmark and the feature it tests "share one source of truth" for ground truth — that was the exact tautology FR-017 exists to prevent: a benchmark whose subject can only lose to scenario-authoring error isn't evidence of anything. Ground-truth verdicts are authored by a human (or a process distinct from the scenario generator) reading the clause and evidence independently, using real historical design-partner determinations once access is confirmed (specs/003's Assumptions) as the preferred source precisely because those predate and don't depend on the kernel's own code.

**Alternatives considered**: Forcing Decide-axis scenarios into LongMemEval's or NPHardEval's categories — rejected; neither task family resembles "evaluate one compliance clause against evidence," and bending the scenario design to fit an ill-suited external category would produce numbers that look comparable to a published benchmark but aren't actually testing the same thing. Deriving ground truth by running `decide.ml` against each scenario — rejected per FR-017; this was the prior (wrong) decision in this file.

## Adversarial scenario seeding (Decide axis)

**Decision**: The Decide-axis seed set (FR-017) MUST include, per requirement kind, at least one scenario in each of: a unit-notation variant (`"6 ft"`, `"6'2\""`, a bare number in the wrong implied unit), a boundary-equality case (measured value exactly equal to the threshold), polarity-inverted phrasing of evidence ("no obstruction present" for a presence check), duplicate/conflicting evidence asserted for the same attribute, and evidence attached to the wrong entity.

**Rationale**: `lib/decide/decide.ml`'s current `evaluate` is a straightforward exact-match/exact-comparison function; a scenario set built only from cases it obviously handles (clean numbers, unambiguous presence/absence) would reproduce the FR-017 tautology by a different route — easy cases that happen not to require authoring effort instead of ground truth that happens to be derived from the kernel. Both failure modes produce the same symptom (`decide_kernel` scoring suspiciously well) and SC-008's ≤98% bar is the backstop that catches either.

**Alternatives considered**: Relying on scenario *volume* alone (many easy cases) to produce a stable number — rejected; volume doesn't substitute for adversarial coverage, and a large set of uniformly easy cases is exactly as tautological as a small one.

## Baseline ladder and judge model (Decide axis)

**Decision**: `llm_only` (FR-013) is replaced by a four-condition ladder (FR-018) — freeform, structured-output, structured-output-with-reasoning, structured-output-with-reasoning-and-self-check — each reported separately, with `decide_kernel` headlined against the strongest rung rather than the weakest. Grey-band judging for this axis (FR-019) uses a model from a different family than any model under test, blinded to condition identity, sampled k≥3 with order randomized, calibrated against a human-labeled subset.

**Rationale**: A single unspecified freeform prompt is the first thing a skeptical external reviewer (spec.md's User Story 3) will attack, and with freeform text a verdict that must be regex-parsed makes parse failures look like wrong answers — the harness would partly be measuring its own parser, not the LLM. Structured output removes that confound; the full ladder shows whether Gantry's advantage survives a well-prompted baseline rather than only a weak one, which is the more defensible and more durable claim. Same-model judging has well-documented self-preference bias that would bias results in exactly the direction that flatters the LLM baseline under test.

**Alternatives considered**: A single best-effort prompt — rejected per the reasoning above. Using the same model family for judging to save on API surface/cost — rejected; the bias risk outweighs the convenience, and FR-023's cost tracking makes the actual extra cost visible and boundable anyway.

## RAG baseline construction

**Decision**: A minimal semantic index: every asserted fact rendered as a short text chunk including its timestamp (for example, "job_42's measured_clearance_ft is 6.0, asserted 2026-03-01T00:00:00Z"), embedded, retrieved at an explicitly pinned top-k by similarity to the probe question, and given to the LLM as context — nothing more elaborate (no rerank, no hybrid search, no chunk-size tuning pass). Per FR-026: report accuracy sensitivity at k ∈ {3, 10, all-versions-of-the-probed-(entity,attribute)}; record the embedding model/version on `Run`; report gold-fact recall@k (did the correct chunk get retrieved at all) separately from final answer accuracy.

**Rationale**: The spec explicitly calls this a comparison floor, not a shippable RAG product (see Assumptions). This minimal version is still enough to exhibit RAG's real, already-documented failure mode for this benchmark's purpose: semantic retrieval has no notion of "as of transaction T," so it will surface something plausible-sounding rather than the temporally correct fact once a correction has been asserted — which is exactly the distinction this benchmark exists to measure. An unpinned or small top-k among near-identical correction chunks ("status is X, asserted T1" vs. "status is Y, asserted T2") makes retrieval close to arbitrary, which would mean the benchmark measures toy-index recall rather than RAG's real temporal blindness; separating retrieval (recall@k) from generation (answer accuracy given what was retrieved) turns "we beat RAG" into "we beat RAG even when retrieval succeeded," the more defensible claim.

**Alternatives considered**: A production-grade hybrid/rerank RAG pipeline — rejected as disproportionate engineering effort for a baseline whose job is to be a reasonable floor, not a competitive product. Leaving top-k unpinned/implementation-defined — rejected per FR-026; it would make the RAG condition's result sensitive to an untracked implementation detail.

## Naive-KV baseline construction

**Decision**: A flat `entity -> attribute -> latest value` table, overwritten (not appended) on every new assertion, with no history retained at all.

**Rationale**: Isolates exactly one variable — does persistent state alone (with no history or provenance) already solve the problem, or does the EAVT log's time-travel/provenance specifically add value on top of "just remembering the current value somewhere." This is the cleanest possible version of that control.

**Alternatives considered**: None meaningfully simpler exist; this is the floor by construction.

## Gantry condition integration (Infer axis)

**Decision**: The harness drives a real agent loop with the actual `gantry-mcp` server's tools available via an MCP client, calling the real `transact`/`query` surface defined in `001-fact-grounding-log`'s contracts — not a Python reimplementation of the EAVT store.

**Rationale**: A benchmark result for "Gantry" that actually exercises a Python model of Gantry, rather than the real `gantry-mcp` binary, would not be evidence about the product. This is also why this condition's execution (not its scenario/harness design) is sequenced after `001-fact-grounding-log` ships, consistent with the plan's Constitution Check.

**Alternatives considered**: Reimplementing a lightweight Python version of the fact log for benchmark convenience — rejected; defeats the purpose.

## Gantry condition integration (Decide axis)

**Decision**: `conditions/decide_kernel.py` and `conditions/llm_with_decide_tool.py` (FR-021) both call the real `bin/decide` OCaml binary as a subprocess — stdin: `{rule_set_version, requirement: {kind, clause, ...}, evidence: [{entity, attribute, value, value_kind, asserted_by, provenance_class, asof?, valid_until?}, ...]}`; stdout: `{verdict, clause, reason, rule_set_version, evaluated_at}` — never a Python reimplementation of the decision logic. The key is `evidence`, not `facts`: a prior revision of `decide-cli-contract.md` used `facts` and silently treated an absent key as "legitimately empty," which would have also silently accepted a mis-keyed payload under the old name as a zero-evidence scenario instead of erroring; the contract now requires `evidence` to be present even when empty. Numeric fact values are sent as decimal strings with an explicit `value_kind`, never JSON floats, matching `Decide.evaluate`'s own no-float constraint (ADR-0022) at the wire boundary too. This is real, built code as of this revision (`bin/decide/main.ml`), not a future design — SC-011 requires every Decide-axis run to actually exercise it rather than a hardcoded fixture.

**Rationale**: Same reasoning as the Infer-axis decision above — a benchmark number for "Gantry's Decide stage" has to exercise the actual OCaml kernel through its real callable boundary, not a Python stand-in and not `bin/spike/decide_demo.ml`'s hardcoded inputs (which is what this condition would have silently depended on before `bin/decide` existed). Unlike the Infer axis, this integration has no blocking dependency: `lib/decide/decide.ml` and now `bin/decide` are both real, merged code today. `llm_with_decide_tool` reuses the same subprocess call as its tool implementation, so both conditions exercise the identical boundary.

**Alternatives considered**: Reimplementing `evaluate`'s match logic in Python for benchmark convenience — rejected, same reason as the Infer axis's naive-KV-vs-reimplementation tradeoff; defeats the purpose of the comparison. Waiting for `lib/mcp` and using the MCP surface instead — rejected: `bin/decide`'s stdin-JSON contract is simpler to stand up and sufficient for a benchmark harness that doesn't need MCP's tool-discovery ceremony. (`lib/mcp` was an empty stub when this was written; it has since shipped — spec 001's fact-log tools via `bin/mcp` + `shim/gantry-mcp` — but it exposes factlog only, not `decide`, so the rejection stands on the second ground. `decide_kernel.py` should move to an MCP surface if/when `decide` is exposed over one, for the same reason `fact_log.py` must use the real `gantry-mcp` binary rather than a shortcut.)

## Run cost/scope bounding

**Decision**: Fix a bounded scenario count per run and pin the model/version explicitly per FR-006, rather than attempting an open-ended or continuously-growing scenario set.

**Rationale**: Published benchmarks in this space deliberately bound themselves to stay tractable and comparable over time — LongMemEval ships 500 fixed questions; NPHardEval refreshes a fixed 900 instances monthly rather than growing unbounded. Gantry's benchmark should follow the same discipline: a fixed, versioned scenario set per release, extended deliberately rather than organically, so that Run-over-Run comparisons stay meaningful.

**Alternatives considered**: An unbounded, continuously-expanding scenario corpus — rejected; makes Run-to-Run comparisons incomparable and makes cost/runtime unpredictable, working against FR-009's determinism goal in spirit even where it doesn't violate it to the letter.
