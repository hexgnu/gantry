# Phase 0 Research: Grounding Benchmark

## Harness language/ecosystem

**Decision**: Python 3.11+ with pytest, as a separate project (`benchmarks/grounding/`) outside the Rust workspace.

**Rationale**: DeepEval is pytest-native and Python-only; the broader LLM-eval ecosystem (provider SDKs, embedding libraries for the RAG baseline, the published reference implementations for LongMemEval/NPHardEval-style scenario generation) lives in Python. [ADR-0002](../../docs/adr/0002-rust-as-primary-language.md)'s Rust mandate is scoped to the core product engine, not internal eval tooling — see Constitution Check in plan.md.

**Alternatives considered**: A Rust-native harness — rejected; it would mean re-implementing grading/CI-gate machinery DeepEval already provides, in an ecosystem with a much thinner set of eval libraries, for tooling that never ships to a customer and has no latency requirement.

## Grading library for the Grey band

**Decision**: DeepEval, used only for outcomes with no directly checkable ground truth (Grey-true/Grey-false). True/False classification is a deterministic diff against the EAVT log's `as_of` state (Infer axis) or the solver's own feasibility/optimality certificate (Solve axis, future) — never an LLM call.

**Rationale**: Matches FR-002/FR-009 — the mechanically-gradable majority of outcomes must be judge-free and reproducible; DeepEval's job is deliberately narrowed to the minority slice where that's not possible (e.g., "is this a reasonable inference from known facts" has no exact-match answer). DeepEval is pytest-native (fits the Testing choice above), ships a dedicated hallucination metric, and is built to function as a CI gate.

**Alternatives considered**: Ragas — rejected again, as in the prior fact-grounding research round; its faithfulness metric is scoped to "did the answer stick to retrieved context," not "is this a reasonable inference beyond directly grounded fact," a different question. TruLens — more tracing/observability-oriented, less suited to a batch benchmark run that produces one Report per Run. A fully bespoke judge pipeline — rejected per FR-005 (reuse an existing, independently-maintained library).

## Scenario design basis

**Decision**: Adapt LongMemEval's five task categories (information extraction, multi-session reasoning, temporal reasoning, knowledge updates, abstention) into synthetic insurance-claims scenarios with programmatically generated, known ground truth — not LongMemEval's released dataset itself.

**Rationale**: Satisfies FR-004 (build on an existing published benchmark's task design, so results are discussable in the same terms as that external benchmark) while satisfying FR-008 (insurance-domain only) and the spec's synthetic/known-ground-truth assumption. LongMemEval's actual dataset is general-chat-assistant conversation data — not insurance-domain, and not exercising the EAVT log's `as_of`/provenance capabilities, which are the entire point of what Gantry's condition needs to be tested on.

**Alternatives considered**: Using LongMemEval's released dataset directly — rejected for the reasons above; it would test something adjacent to, but not actually, Gantry's differentiator.

## RAG baseline construction

**Decision**: A minimal semantic index: every asserted fact rendered as a short text chunk (for example, "claim_42's amount is $62,000, asserted 2026-03-01"), embedded, retrieved top-k by similarity to the probe question, and given to the LLM as context — nothing more elaborate (no rerank, no hybrid search, no chunk-size tuning pass).

**Rationale**: The spec explicitly calls this a comparison floor, not a shippable RAG product (see Assumptions). This minimal version is still enough to exhibit RAG's real, already-documented failure mode for this benchmark's purpose: semantic retrieval has no notion of "as of transaction T," so it will surface something plausible-sounding rather than the temporally correct fact once a correction has been asserted — which is exactly the distinction this benchmark exists to measure.

**Alternatives considered**: A production-grade hybrid/rerank RAG pipeline — rejected as disproportionate engineering effort for a baseline whose job is to be a reasonable floor, not a competitive product.

## Naive-KV baseline construction

**Decision**: A flat `entity -> attribute -> latest value` table, overwritten (not appended) on every new assertion, with no history retained at all.

**Rationale**: Isolates exactly one variable — does persistent state alone (with no history or provenance) already solve the problem, or does the EAVT log's time-travel/provenance specifically add value on top of "just remembering the current value somewhere." This is the cleanest possible version of that control.

**Alternatives considered**: None meaningfully simpler exist; this is the floor by construction.

## Gantry condition integration

**Decision**: The harness drives a real agent loop with the actual `gantry-mcp` server's tools available via an MCP client, calling the real `transact`/`query` surface defined in `001-fact-grounding-log`'s contracts — not a Python reimplementation of the EAVT store.

**Rationale**: A benchmark result for "Gantry" that actually exercises a Python model of Gantry, rather than the real `gantry-mcp` binary, would not be evidence about the product. This is also why this condition's execution (not its scenario/harness design) is sequenced after `001-fact-grounding-log` ships, consistent with the plan's Constitution Check.

**Alternatives considered**: Reimplementing a lightweight Python version of the fact log for benchmark convenience — rejected; defeats the purpose.

## Run cost/scope bounding

**Decision**: Fix a bounded scenario count per run and pin the model/version explicitly per FR-006, rather than attempting an open-ended or continuously-growing scenario set.

**Rationale**: Published benchmarks in this space deliberately bound themselves to stay tractable and comparable over time — LongMemEval ships 500 fixed questions; NPHardEval refreshes a fixed 900 instances monthly rather than growing unbounded. Gantry's benchmark should follow the same discipline: a fixed, versioned scenario set per release, extended deliberately rather than organically, so that Run-over-Run comparisons stay meaningful.

**Alternatives considered**: An unbounded, continuously-expanding scenario corpus — rejected; makes Run-to-Run comparisons incomparable and makes cost/runtime unpredictable, working against FR-009's determinism goal in spirit even where it doesn't violate it to the letter.
