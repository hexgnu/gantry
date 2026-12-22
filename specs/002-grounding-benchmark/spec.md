# Feature Specification: Grounding Benchmark

**Feature Branch**: `002-grounding-benchmark`

**Created**: 2026-12-08

**Status**: Draft

**Input**: User description (revised 2026-12-21 — a third axis added after
a cross-spec consistency pass found the original two axes could never
produce a benchmark number for specs/003, the feature that's actually
real and partner-validated; revised 2026-12-17 to rescope from insurance
to telecom per [ADR-0024](../../docs/adr/0024-beachhead-vertical-telecom.md);
original insurance framing preserved in git history, not restated here):
"Build a repeatable evaluation harness that proves (or disproves) whether
Gantry's symbolic grounding is fundamentally better than calling an LLM
directly, across three axes: (1) the Infer axis — memory/temporal
grounding, comparing the fact-grounding-log feature against LLM-only,
RAG, and naive-key-value baselines; (2) the Decide axis — grounded
compliance evaluation, comparing specs/003's requirement-evaluation
kernel (grounded evidence -> cited verdict) against an LLM given the same
clause and evidence and asked to judge directly; and (3) the Solve
axis — combinatorial/optimization grounding, comparing an ASP/SMT-backed
solver against LLM-only and LLM-writes-its-own-solver-code baselines,
informed by published NPHardEval/OptiMUS results. Primary user is the
Gantry team, needing a defensible numeric answer for build decisions and
skeptical design partners/investors; secondary user is a technical
evaluator at a prospective telecom design partner who needs to trust the
result independently. Build on an existing, independently-maintained
benchmark's task design and an existing, independently-maintained
evaluation library rather than inventing either from scratch, where one
exists — the Decide axis has no external published benchmark to build on
(see Assumptions) and uses specs/003's own real validation cases instead.
Scope limited to the telecom field-compliance beachhead vertical (job/
technician/equipment facts, not claims); no other verticals yet. The
Solve axis is specified but explicitly blocked on a Solve-stage tool that
doesn't exist yet; the Decide axis, uniquely, is NOT blocked — specs/003's
kernel already exists and runs today. Grading uses a four-way outcome
taxonomy (True/False/Grey-true/Grey-false), mechanically checked against
ground truth wherever possible. The Infer and Solve Gantry conditions'
benchmark question additionally shifts from 'can it remember/solve' to
'does it faithfully use the tool result it was given' — a distinct
tool-trust metric; the Decide axis has no such metric, since its Gantry
condition is a pure deterministic evaluation with no agent-loop/tool-
override step (see Assumptions). Gantry itself is an integration layer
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

### User Story 2 - Get a defensible numeric answer for the Decide axis (Priority: P1)

The Gantry team needs to know whether grounding a compliance verdict
through specs/003's requirement-evaluation kernel — `evaluate(requirement,
grounded_facts) -> Compliant | Non_compliant(reason) | Cannot_evaluate(reason)`
— actually produces a more correct, more trustworthy result than asking
an LLM to judge the same clause and evidence directly. Unlike the other
two axes, the real Gantry condition here is not blocked on anything else
getting built first — specs/003's kernel exists and runs today — so this
is the one axis that can deliver a complete, real comparison immediately.

**Why this priority**: specs/003 is the most validated, most real thing
Gantry has (a live design-partner relationship, a working kernel) — a
benchmark that can't say anything about it is not useful for the
decision it needs to inform. This axis also needs no dependency to exist
first, making it the fastest path to a real number of any axis.

**Independent Test**: Run the harness against a fixed set of telecom
compliance requirement+evidence scenarios — with ground truth authored
independently of `lib/decide/decide.ml`'s own logic, by whoever is not
writing the scenario generator (see FR-017) — across the full
Decide-axis condition roster (FR-018's baseline ladder plus
`decide_kernel` and `llm_with_decide_tool`), using the same underlying
model across every LLM condition and a *different* model for Grey-band
judging (FR-019). Produce a report showing each condition's accuracy on
verdict correctness and on cited-reason correctness as the two distinct
figures FR-014 already required, plus the 3×3 confusion matrix FR-020
requires — independently of whether the Infer or Solve axis exists yet.

**Acceptance Scenarios**:

1. **Given** a fixed set of requirement+evidence scenarios whose ground
   truth was authored independently of the kernel under test, including
   scenarios deliberately designed to be hard for the kernel (unit
   variants, boundary-equality cases, polarity phrasing, evidence
   attached to the wrong entity — FR-017), **When** the harness runs
   every Decide-axis condition against them, **Then** it produces a
   report where `decide_kernel`'s accuracy is NOT reported or expected
   at or near 100% by construction — a result that clean is itself a
   signal the scenario set is tautological, not a success (corrects
   `quickstart.md`'s earlier stated expectation, which was exactly this
   mistake).
2. **Given** a scenario where the required evidence is missing entirely,
   **When** every condition is run, **Then** the report shows whether
   each one correctly returns `Cannot_evaluate` rather than guessing
   `Compliant` or `Non_compliant` — this is the specific failure mode
   specs/003 was built to avoid, so it must be visible as its own figure,
   not folded into overall accuracy, and distinguished from
   over-abstention (a decidable case where a condition abstains anyway)
   per FR-020.
3. **Given** the bare `decide_kernel` condition specifically, **When**
   the report is produced, **Then** it requires no tool-trust/override
   figure (unlike the Infer/Solve Gantry conditions, and unlike
   `llm_with_decide_tool` below) — there is no agent-loop step to
   override, the kernel's output is the verdict directly (see
   Assumptions).
4. **Given** the `llm_with_decide_tool` condition (FR-021 — an LLM that
   has the decide-kernel as a callable tool and must answer the
   technician's question in its own words), **When** the report is
   produced, **Then** it DOES carry a tool-trust/override figure, since
   this condition — not bare `decide_kernel` — is the one that represents
   how specs/003 actually ships (an existing field-compliance app's LLM
   layer presenting Gantry's verdict to a technician), and overriding a
   `Cannot_evaluate` into reassuring prose is exactly the failure worth
   measuring here.

---

### User Story 3 - Make the result trustworthy to a skeptical outsider (Priority: P2)

A technical evaluator at FieldOS (the field-service platform Gantry integrates with as a grounding layer — see ADR-0020/0024, specs/003) is asked to assess whether Gantry's grounding claim is real or marketing. They should be able to review the benchmark's methodology and per-scenario results and reach their own conclusion, rather than being asked to take the vendor's summary on faith.

**Why this priority**: A benchmark the team runs on itself and reports only a headline number from is not more convincing than the architecture-diagram problem it's meant to solve. This priority is what turns the P1 result into something usable in a sales or fundraising conversation.

**Independent Test**: Hand the report and methodology (not the underlying team) to someone unfamiliar with the project, and confirm they can correctly state which conditions outperformed which others, and roughly by how much, using only what's in the report.

**Acceptance Scenarios**:

1. **Given** the Infer-axis report, **When** an outside technical reviewer inspects it without talking to the team, **Then** they can correctly rank the four conditions and cite the specific scenario categories where each one failed.
2. **Given** the Decide-axis report, **When** the same reviewer inspects it, **Then** they can correctly state whether the Gantry decide-kernel outperforms LLM-only on verdict correctness and on the `Cannot_evaluate`-vs-guessing failure mode specifically.
3. **Given** either report, **When** the reviewer asks "how was this graded," **Then** the answer is traceable to a mechanical ground-truth check for the majority of outcomes, with judgment-based grading clearly marked as such for the remainder.

---

### User Story 4 - Extend the same proof to the Solve axis once it's buildable (Priority: P3)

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
- What happens when a Decide-axis condition reaches the correct verdict (`Compliant`/`Non_compliant`/`Cannot_evaluate`) but cites a wrong or irrelevant reason? (Verdict correctness and cited-reason correctness are reported as two distinct figures, not folded into one accuracy number — a right-answer-wrong-reason result is not the same claim as a fully-correct one, and conflating them would hide exactly the failure mode specs/003 exists to catch.)
- What happens when `decide_kernel` scores at or near 100% on the Decide-axis scenario set? (Corrected per the cross-spec consistency review, 2026-12-21: this is NOT treated as a successful result. Ground truth for this axis must be authored independently of the kernel being tested, per FR-017 — a benchmark whose subject can only lose to scenario-authoring error isn't measuring anything, and a near-100% score is the specific symptom of that mistake, not evidence of a working grounding layer. This exact failure mode was present in this spec's own prior revision, which explicitly predicted the near-100% result in `quickstart.md` as the expected outcome — that expectation has been corrected.)

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: Harness MUST run the same fixed set of scenarios against every Infer-axis condition (LLM-only, RAG, naive-key-value, Gantry fact log), holding the underlying model constant across conditions so the comparison isolates the memory architecture.
- **FR-002**: Harness MUST classify every scenario outcome into exactly one of True, False, Grey-true, or Grey-false, using a mechanical ground-truth check wherever an outcome is directly verifiable, and reserving judgment-based grading only for outcomes with no directly checkable ground truth.
- **FR-003**: Harness MUST report, per condition, the proportion of outcomes in each of the four buckets, broken out by question category (current-state, point-in-time, provenance) and by scenario length/complexity.
- **FR-004**: Scenario design MUST be built on an existing, independently-published benchmark's task categories rather than invented from scratch, so results remain comparable to already-published baseline numbers for those same task categories.
- **FR-005**: The judgment-based (Grey-band) portion of grading MUST use an existing, independently-maintained evaluation library rather than a bespoke grading pipeline built from scratch for this feature. *Implementation status (2026-12-21): not met as built — `grading/judged.py` is a bespoke blinded k-vote judge over raw Ollama calls; `deepeval` is imported only for a `DeepEvalBaseLLM` wrapper class that the judging path never uses. Pending rework (#10); recorded honestly rather than claimed.*
- **FR-006**: Every harness run MUST record which underlying model and model version was used, so results remain interpretable as models change over time.
- **FR-007**: For every Gantry condition, the harness MUST additionally report a tool-trust/override rate — the rate at which the agent had access to a correct tool-provided answer but stated something inconsistent with it — reported separately from that condition's accuracy figure.
- **FR-008**: All scenarios in this release MUST be grounded in the telecom field-compliance domain (job/technician/equipment facts, consistent with specs/003's grounded-evidence-evaluation scope) per [ADR-0024](../../docs/adr/0024-beachhead-vertical-telecom.md); scenarios from other verticals are explicitly out of scope for this release. (Rescoped from an original insurance-claims framing — see git history for that version.)
- **FR-009**: For any outcome with a mechanically-checkable ground truth, re-running the harness against the same scenario and condition MUST produce the same classification every time.
- **FR-010**: The harness's report MUST be reviewable by someone outside the company without further explanation from the team — methodology, the scenario set, and per-outcome classifications must all be inspectable, not just a summary score.
- **FR-011**: The harness MUST define a Solve-axis comparison (LLM-only, LLM-writes-own-solver-code, Gantry solver-tool), using the same four-bucket taxonomy and an existing published benchmark's task design, structured so it is executable once a Solve-stage tool exists — execution itself is not required until that dependency exists.
- **FR-012**: When an axis or condition cannot be run due to a missing dependency, the harness MUST clearly report that fact and why, rather than skipping it silently or substituting a placeholder result.
- **FR-013 (corrected — stale since FR-018/FR-021 were added; originally named only two conditions)**: Harness MUST run the same fixed set of requirement+evidence scenarios against the full Decide-axis condition roster — the `llm_only` ladder (FR-018), bare `decide_kernel`, and `llm_with_decide_tool` (FR-021) — holding the underlying model and the clause/evidence text given to every condition constant, so the comparison isolates symbolic-evaluation-with-cited-reason vs. LLM judgment over identical input.
- **FR-014**: For the Decide axis, harness MUST report verdict correctness (`Compliant`/`Non_compliant`/`Cannot_evaluate`, mechanically checked against ground truth) and cited-reason correctness (judged, per FR-005) as two distinct figures — never merged into one accuracy number (see Edge Cases).
- **FR-015**: Decide-axis scenario design is exempt from FR-004's "build on an existing published benchmark" requirement — no independently-published benchmark exists for grounded compliance-evidence evaluation — and instead MUST be built on specs/003's own real or synthetic validation cases (see Assumptions); this is a deliberate, named exception to FR-004, not an oversight.
- **FR-016 (narrowed per cross-spec consistency review, 2026-12-21)**: The bare `decide_kernel` condition specifically MUST NOT report a tool-trust/override figure (FR-007) — that metric presumes an agent-loop step that can disregard a tool's result, which a direct, non-agentic call to the decide-kernel does not have. This does NOT exempt `llm_with_decide_tool` (FR-021), which does have that step and MUST report the figure.
- **FR-017**: Decide-axis scenario ground truth MUST be authored independently of `lib/decide/decide.ml`'s own evaluation logic — by a person or process other than whoever writes the scenario generator — and the seed set MUST deliberately include cases the kernel might get wrong: unit-notation variants (e.g. `"6 ft"`, `"6'2\""`, a bare `72` meant as inches), boundary-equality cases, polarity-inverted phrasing, duplicate or conflicting evidence for one attribute, and evidence attached to the wrong entity. A Decide-axis report where `decide_kernel` scores at or near 100% MUST be treated as a signal the scenario set is tautological, not as a success (see Edge Cases).
- **FR-018 (corrected — the freeform rung's answer space was unspecified)**: The `llm_only` condition family (FR-013) MUST be a ladder of four prompting strategies, each run and reported as its own condition, not one unspecified prompt: freeform text; structured output constrained to the verdict schema; the same structured output preceded by a reasoning step; and the reasoning version followed by a self-check pass. EVERY rung, including freeform, MUST describe all three verdicts as valid answers — `compliant`, `non_compliant`, and `cannot_evaluate` as an explicit, described option, not just the two rungs that happen to use a structured schema — and that description is part of what `prompt_version` (FR-022) hashes. Without this, most of the `Cannot_evaluate`-vs-guessing gap SC-007/User Story 2 AC2 cares about would be an artifact of the freeform rung never having been told abstaining was allowed, not a real capability difference. `decide_kernel` is headlined against the best-performing rung, not against freeform alone.
- **FR-019**: Grey-band judging for the Decide axis MUST use a model from a different family than whichever model is under test as an LLM condition, to avoid self-preference bias; the judge MUST be blinded to which condition produced the text under evaluation, run across k≥3 samples with presentation order randomized, and calibrated against a human-labeled subset, with the judge/human agreement rate reported in the Report. That agreement rate MUST be ≥0.8 for a Run's judged figures to be published without qualification (SC-012); below that floor, judged figures are still reported but flagged `provisional`, never silently presented at full confidence. Nominal blinding is not sufficient where a condition's output is trivially identifiable regardless of label (e.g. `decide_kernel`'s reason is a fixed template per requirement kind) — the Report MUST note, next to `judge_human_agreement_rate`, that blinding is only as effective as the output's own stylistic distinguishability.
- **FR-020**: For the Decide axis, mechanical reason-grading MUST be decomposed into clause-citation correctness (does the cited clause id match ground truth, mechanical) and quantity-fidelity (does every number the reason cites appear in the requirement or evidence, mechanical, yielding a fabrication rate) before any residue is judged for explanation adequacy — per FR-014, none of the three may be merged into one figure. Verdict-correctness itself MUST be reported as a 3×3 confusion matrix (`Compliant`/`Non_compliant`/`Cannot_evaluate` actual vs. predicted) per condition, with the false-`Compliant` rate (predicted compliant, actually non-compliant — a real safety miss) and the false-confidence rate (predicted compliant/non-compliant, actually `Cannot_evaluate` — overconfidence) and over-abstention rate (predicted `Cannot_evaluate`, actually decidable) reported as named figures, not collapsed into one accuracy percentage that would treat all three as equally costly.
- **FR-021**: The Decide-axis condition roster MUST include `llm_with_decide_tool` — an LLM given the decide-kernel as a callable tool, which must answer the technician's question in its own words — in addition to bare `decide_kernel` (kernel-only reference point) and the FR-018 ladder; this is the condition that represents specs/003's actual shipped integration shape (an existing field-compliance app's LLM layer calling Gantry via MCP, ADR-0020), which bare `decide_kernel` alone does not.
- **FR-022**: Every Run and Outcome MUST record a `prompt_version` (a content hash of the exact prompt text used) for every LLM-involving condition; prompt text itself MUST be checked into the repository as versioned files, not embedded inline in harness code, so SC-005's reproducibility claim is verifiable for LLM conditions, not just mechanically-graded ones.
- **FR-023**: Every Outcome MUST record token counts, estimated cost, and latency for any LLM/judge call involved in producing it (including Grey-band judging calls); the Report MUST aggregate these per condition, since a cost/latency comparison is a more defensible claim than an accuracy delta an evaluator can dispute ("beats a 7B model at 1/10000 the cost" vs. "beats it by 12 points").
- **FR-024**: Every LLM condition MUST be run with an explicitly pinned temperature and seed (recorded on Run), sampled k≥3 times per scenario, and reported as a mean with a confidence interval (e.g. Wilson interval) plus a same-condition consistency rate — a single sample per scenario against a handful of seed scenarios cannot separate conditions statistically and MUST NOT be presented as if it can. *Implementation status (2026-12-21): per-scenario k-sampling of the model under test does not exist — `run.py` hardcodes `samples_per_scenario=1`. The `GROUNDING_JUDGE_K` env var controls the judge's vote count (default 3), not scenario sampling. `report.py`'s Wilson-interval/consistency path only activates at `samples_per_scenario >= 3`, which no current run reaches.*
- **FR-025**: The harness MUST define `llm_only` precisely (exactly what context/history it receives) for every axis it appears in, and for the Infer axis specifically MUST include a distinct, separately-reported "full-history-in-context" condition if any `external_benchmark_refs` citation assumes one (e.g. LongMemEval's full-history condition) — citing an external number next to an undefined or differently-scoped local condition breaks SC-002's comparability claim.
- **FR-026**: The RAG baseline (research.md) MUST pin an explicit top-k, report accuracy sensitivity at k ∈ {3, 10, all-versions-of-the-probed-attribute}, include the fact's timestamp in the embedded chunk text, record the embedding model/version on Run, and report gold-fact recall@k separately from final answer accuracy — so a RAG loss is attributable to retrieval failure or to generation failure, not left ambiguous.
- **FR-027**: Every Report MUST state each condition's gate-rejection rate (grounding failures routed to human review) and `Cannot_evaluate` rate as first-class figures alongside accuracy — a condition that is "never wrong" because it refuses to answer on a large fraction of scenarios is a distinct outcome from one that answers correctly, and the harness MUST be able to tell them apart in its report, not just in raw outcomes.

### Key Entities *(include if feature involves data)*

- **Scenario**: a single benchmark task instance — for the Infer axis, a sequence of asserted/corrected facts plus one or more probe questions; for the Decide axis, one compliance requirement plus the grounded evidence captured for it, with ground truth authored independently of the kernel under test (FR-017); for the Solve axis, a single constrained-optimization problem instance — each with a known, checkable ground truth.
- **Condition**: one architecture under test. Infer axis: LLM-only (FR-025-precise), a full-history variant where cited, RAG, naive-key-value, Gantry fact log. Decide axis: the FR-018 four-rung `llm_only` ladder, bare `decide_kernel`, `llm_with_decide_tool` (FR-021). Solve axis: LLM-only, LLM-writes-own-solver-code, Gantry solver-tool.
- **Outcome**: the result of running one scenario against one condition, classified as True, False, Grey-true, or Grey-false; for the Decide axis, verdict-correctness (as a 3×3 confusion-matrix cell, FR-020), clause-citation correctness, quantity-fidelity, and explanation-adequacy are tracked as four distinct classifications per Outcome, not one (FR-014/FR-020). Every Outcome involving an LLM/judge call also carries `prompt_version` (FR-022) and token/cost/latency figures (FR-023).
- **Run**: one full execution of the harness across all scenarios and all currently-runnable conditions on one axis, tagged with the model/version, temperature, seed (FR-024), and — for Decide-axis judging — the judge model/version and judge/human agreement rate (FR-019), producing a Report.
- **Report**: the aggregated, inspectable output of a Run — per-condition and per-category accuracy breakdowns, the 3×3 confusion matrix and named safety figures for the Decide axis (FR-020), gate-rejection/`Cannot_evaluate` rates (FR-027), cost/latency aggregates (FR-023), plus the tool-trust/override figure for Infer/Solve Gantry conditions and `llm_with_decide_tool` (not bare `decide_kernel`, FR-016/FR-021).

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: The harness produces a complete Infer-axis report across all four conditions on its first run, with every outcome traceable to the reasoning behind its classification.
- **SC-002**: The Infer-axis and Solve-axis report methodologies and task categories are recognizable against at least one already-published external benchmark's results, so the numbers can be discussed in the same terms as that external benchmark rather than as an unverifiable in-house figure. (The Decide axis is exempt per FR-015 — see SC-007.)
- **SC-003**: A technical reviewer outside the company, given only the report and its methodology, correctly ranks the four Infer-axis conditions and names the specific question categories where each underperforms, without needing to ask the team anything.
- **SC-004**: Every Infer/Solve run's report states the Gantry condition's tool-trust/override rate as a distinct figure, never merged into its accuracy number.
- **SC-005**: Re-running the harness against an unchanged scenario set and model version reproduces identical True/False classifications 100% of the time.
- **SC-006**: Once a Solve-stage tool exists, running the Solve-axis comparison requires no new scenario-design or grading-methodology decisions — only execution against already-specified scenarios.
- **SC-007**: The harness produces a complete Decide-axis report across the full condition roster (FR-018/FR-021) on its first run — unlike SC-001/SC-006, with no dependency to wait on first — with verdict-correctness and cited-reason-correctness reported as distinct figures, and the `Cannot_evaluate`-vs-guessing failure mode visible as its own breakout.
- **SC-008 (rescoped — a prior revision's bare 98% figure was itself gameable)**: Report `per_condition`/`confusion_matrix` figures MUST be broken out by `Scenario.adversarial_kind` (FR-017), not only by `category`. No Decide-axis report shows `decide_kernel` at or above 98% verdict-correctness on the `adversarial_kind: "none"` subset specifically; if one does, that is treated as a scenario-design defect in the *easy* cases to fix, not a result to publish. Scoring well on the deliberately-hard (`unit_variant`/`boundary_equality`/`polarity`/`duplicate_evidence`/`wrong_entity`) subset is not evidence of tautology — it's the expected outcome once the kernel actually handles those cases correctly — so the tripwire is scoped to the subset where a suspiciously-clean score is actually suspicious.
- **SC-009**: Every Decide-axis report states the false-`Compliant` rate (FR-020) as its own headline figure, separate from and never averaged into overall verdict-correctness, for every condition including `decide_kernel`.
- **SC-010**: Every LLM-involving Outcome in every axis carries a non-null `prompt_version`, token count, and cost figure (FR-022/FR-023); a Report missing any of these for an LLM condition is incomplete, not merely sparse.
- **SC-011**: `decide_kernel`'s callable interface (the process boundary FR-013 depends on — `bin/decide`, a real stdin/stdout-JSON CLI as of this revision, see research.md) is exercised by an actual subprocess call from `benchmarks/grounding/`'s Python code in every Decide-axis run — never a hardcoded/in-OCaml-demo stand-in — so a "Decide axis ran" claim is evidence about the real integration path, not about a fixture.
- **SC-012**: Any Run whose `judge_human_agreement_rate` falls below 0.8 (FR-019) reports its judged figures (`reason_classification`'s judged portion, `explanation_adequacy`) with `provisional: true`, never presented with the same confidence as a Run that cleared the floor.

## Assumptions

- A minimal, good-faith RAG baseline (a simple semantic index over the same asserted facts rendered as short documents) is sufficient for this benchmark; it is a comparison floor, not a shippable RAG product.
- A minimal naive-key-value baseline (current-value-only storage, no history) exists purely as a control to isolate what "having persistent state at all" buys you, separate from what time-travel/provenance buys on top of it.
- "An existing, independently-maintained evaluation library" and "an existing, independently-published benchmark's task categories" (FR-004, FR-005) refer to the specific choices already settled in prior planning discussion for this feature's design phase — this spec records the requirement, not the specific product names, consistent with keeping implementation choices out of the specification itself. The Decide axis is the one exception to the benchmark-task-categories half of this (FR-015) — there is no published benchmark for grounded compliance-evidence evaluation to build on.
- The underlying LLM is held constant and version-pinned within a single run across all conditions, so the comparison isolates the memory/reasoning architecture rather than model quality; cross-run comparisons across different model versions are informational, not treated as apples-to-apples.
- Telecom field-compliance scenarios (job/technician/equipment facts) are synthetic, programmatically generated with known ground truth — not drawn from real FieldOS customer data, consistent with the fact-grounding-log feature's own demand-validation-stage scope. Real FieldOS evaluation data remains a future validation step (see specs/003's Assumptions), not a dependency of this harness being buildable. Decide-axis scenarios specifically should mirror specs/003's own requirement kinds (a numeric-threshold clause, an evidence-presence clause) as the synthetic basis, consistent with FR-015.
- The Solve-axis user story is specified in full now but is explicitly blocked on a Solve-stage tool that does not yet exist (see `docs/adr/0005-solve-stage-asp-smt-dual-backend.md`, status Proposed, amended by `docs/adr/0013-reasoning-agent-pluggable-backend.md` — Solve is now a pluggable, shelled-out boundary rather than a from-scratch-build commitment, which changes what "a Solve-stage tool exists" means architecturally but not this spec's requirement); this feature does not include building that tool.
- The Decide axis, uniquely among the three, has no blocked dependency of either kind: specs/003's `Decide.evaluate` kernel is real, running code (`lib/decide/decide.ml`), AND the process boundary a Python condition needs to call it is also real as of this revision — `bin/decide`, a stdin/stdout-JSON CLI (research.md's Gantry condition integration (Decide axis) section documents its wire contract; SC-011 requires actually exercising it, not a fixture). Bare `decide_kernel` is not an agent-loop/tool-call architecture the way `llm_with_decide_tool` or the Infer/Solve Gantry conditions are, which is why FR-016 excludes only it, not the whole axis, from the tool-trust/override metric.
