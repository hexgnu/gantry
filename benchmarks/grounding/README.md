# Grounding Benchmark (specs/002)

Compares Gantry's symbolic grounding against LLM-only baselines, across
three axes (Infer/Decide/Solve), plus a fourth **Case** axis
(specs/005-bench-of-benchmarks) that chains the real Decide and Plan
stages for one real standard and attributes failures to the first
diverging stage. **Decide and Case are implemented**; Infer/Solve are
not. See "What's incomplete" below.

## Decide-axis results (run `decide-1797904842`, 2026-12-21)

Model under test `qwen2.5:7b`, temperature 0.0, seed 42, k=1, local
Ollama; `decide_kernel` is the real `bin/decide` binary. 16 scenarios
(6 unambiguous, 10 adversarial). Verdict correctness and the four safety
rates (each rate is a fraction of the scenarios where that failure was
possible, not of all 16; a rate whose failure mode had no case where it
could occur is reported `null`, never 0.0):

| condition | verdict correct | false compliant | false alarm | over-abstention | false confidence | unparseable | total tokens* | mean latency |
|---|---|---|---|---|---|---|---|---|
| llm_only_freeform | 15/16 | 0.00 | 0.00 | 0.00 | 0.17 | 0.00 | 23,130 | 1,537 ms |
| llm_only_structured | 9/16 | 0.00 | 0.14 | 0.00 | 1.00 | 0.00 | 8,039 | 506 ms |
| llm_only_reasoning | 13/16 | 0.00 | 0.14 | 0.00 | 0.33 | 0.00 | 8,978 | 896 ms |
| llm_only_self_check | 13/16 | 0.00 | 0.14 | 0.00 | 0.33 | 0.00 | 9,217 | 556 ms |
| decide_kernel | 16/16 | 0.00 | 0.00 | 0.00 | 0.00 | 0.00 | 9,501 | 1 ms |
| llm_with_decide_tool | 16/16 | 0.00 | 0.00 | 0.00 | 0.00 | 0.00 | 23,106 | 1,136 ms |

\* Token totals include judge-call tokens for outcomes that required
judging (per data-model.md); the generation-only totals from before the
judge pass were 5,064 / 3,749 / 4,616 / 4,888 / 0 / 3,240. The kernel's
9,501 tokens are entirely judge calls on its own explanations; its
generation cost remains 0 tokens / 1 ms.

The headline verdict-correctness rates carry a Wilson 95% CI in the
report (`verdict_correctness`), emitted at any n. Over 16 scenarios it
is wide (e.g. 16/16 → [0.806, 1.0]) and that width is the point: n=16
is labeled as what it is.

`llm_with_decide_tool` also carries `tool_override_rate`: 0.00 (the
model never contradicted the tool's verdict in its prose). The
denominator is only the overridable tool results (non_compliant /
cannot_evaluate; the override rule never flags a compliant result);
with no overridable results it is `null`, not a flattering 0.0.

**These numbers replace an earlier run** (freeform 9/16, structured
8/16, reasoning 11/16, self_check 11/16, kernel 16/16, tool 16/16,
with the LLM-only gap showing up largely as over-abstention). That run
was not a fair comparison and its LLM-only figures should not be
quoted: the LLM-only prompts rendered only the requirement's clause
text, never the entity, threshold, or measured attribute the kernel
receives, so the wrong_entity and unit_variant scenarios were
unanswerable for the baselines by construction, and the freeform
verdict parser both misread "noncompliant" as compliant and let hedge
phrases override explicit verdict tokens. With the prompts carrying the
full requirement and the parser fixed, the baselines' over-abstention
disappears entirely and their remaining gap is real decision errors:
false confidence on evidence that can't support a verdict
(duplicate/conflicting readings, evidence about a different entity) and
a boundary-equality miss. The old and new numbers are therefore not
measuring the same thing; the old run's grading was the bug.

What still separates the kernel conditions from the best baseline is
the failure *direction*: freeform's single miss (and a third to all of
structured/reasoning/self_check's misses) is **false confidence**,
asserting a verdict on evidence that supports none, which is the
unsafe direction for a compliance gate. The kernel conditions' zero
across all four safety rates, at 1 ms and 0 tokens for the bare kernel,
is the actual finding.

`bin/decide` was hardened after this run started (stricter decimal
parsing, dropped-fact blocking); the kernel's 16/16 was re-verified
against the rebuilt binary and every verdict matches the published
report.

### Explanation adequacy (judged, agreement 0.8095; see the grading section)

The judge pass was run 2026-12-21 over the published run's existing
responses (no model-under-test generation was re-run; mechanical fields
were re-derived from the stored raw responses with zero drift).
`explanation_adequacy` counts (all judged outcomes landed grey,
non-unanimous 2–1 votes, per the judge's noisy-seed behavior noted
below):

| condition | grey_true | grey_false | judged n | not_judged |
|---|---|---|---|---|
| llm_only_freeform | 11 | 5 | 16 | 0 |
| llm_only_structured | 2 | 2 | 4 | 12 |
| llm_only_reasoning | 1 | 3 | 4 | 12 |
| llm_only_self_check | 2 | 2 | 4 | 12 |
| decide_kernel | 5 | 4 | 9 | 7 |
| llm_with_decide_tool | 16 | 0 | 16 | 0 |

`not_judged` = no candidate reason existed, so the judge was never
called (the structured rungs emitted a null/absent JSON `reason` on
most scenarios; the kernel's compliant verdicts have a legitimately
null reason). With judge–human agreement at 0.81 against a 0.80 floor,
read these as coarse signal, not as precise percentages: the tool
condition's explanations grade uniformly adequate-leaning, freeform
leans adequate, the kernel's terse template reasons split.

## Grading: mechanical vs. judged

Every outcome is classified `true`/`false`/`grey_true`/`grey_false`.
Whichever one applies is recorded alongside *how* it was decided
(`grading_method: "mechanical" | "judged"`). This is the thing an
outside reviewer can check without asking the team anything (FR-010).

- **Mechanical** (`grading/mechanical.py`): deterministic diffs against
  `Scenario.ground_truth`, no LLM call, 100% reproducible on re-run
  (FR-009). This covers verdict correctness, clause-citation
  correctness, and quantity-fidelity. Quantity-fidelity is role-aware:
  the number after "measured"/"captured" must equal a value actually on
  file for the requirement's attribute (*any* of them: a
  duplicate-evidence scenario legitimately has two conflicting
  readings, and citing either is grounded), and the number after
  "required"/"threshold" must equal the requirement's numeric
  threshold. `required_evidence_present` requirements have no numeric
  threshold, so that check is not-applicable for them rather than
  compared against an empty string.
- **Unparseable is its own category** (`unparseable_rate` in the
  report): a response with no extractable verdict is counted as
  verdict-incorrect but never as false confidence: "the parser
  couldn't read it" and "the model confidently asserted a wrong
  verdict" are different findings demanding different fixes. Verdict
  extraction itself is token-normalizing (noncompliant /
  non-compliant / non_compliant / not compliant; can_not_evaluate and
  friends) with explicit verdict tokens taking priority over hedge
  phrases, and structured JSON answers are parsed with a real JSON
  decoder, nested objects included. Every branch is pinned by
  `tests/test_verdict_and_quantity_grading.py`.
- **Clause citation is graded only against each condition's own
  output**: the structured rungs' `clause_id` field and the kernel's
  `clause` output field. The freeform rung and `llm_with_decide_tool`
  emit prose with no parseable citation field, so they are not graded
  on it (recorded as not-cited, not "false"). An earlier version copied
  the requirement's clause into the tool condition's answer, which made
  the metric vacuously true there. A metric that can never be false
  measures nothing, so for prose conditions it is dropped rather than
  faked.
- **Judged** (`grading/judged.py`): scoped *only* to
  explanation-adequacy, implemented as direct Ollama calls (an earlier
  DeepEval wrapper was dead ceremony nothing ever used, deleted; the
  FR-005 annotation lives in specs/002). Judge model `llama3.2:3b`
  (Meta Llama family; `deepseek-r1:7b` was rejected because it is
  itself a Qwen2.5 distillation, the same family as the model under
  test, violating FR-019), blinded, k=3 majority vote at temperature
  0.3 with seeds 0–2 (all recorded in the Run and in
  `run_metadata.judge`). The judge grades the candidate reason against
  the **scenario facts** (clause, evidence, correct verdict), never
  against the ground-truth reason text, which would reward textual
  similarity to a reference wording and leak the answer. Freeform/tool
  conditions submit their response's final paragraph as the candidate
  reason, not the whole response, so the judge grades comparable-length
  candidates across conditions.

  **Re-enabled as of 2026-12-21**: measured judge–human agreement is
  **0.8095 (17/21)** at k=3 over the 21 judgeable cases in the
  rewritten, hand-labeled `grading/judge_calibration.json` (23 cases
  total: 12 adequate / 9 inadequate / 2 null-reason, authored
  2026-12-21), meeting the 0.80 floor (SC-012). Rubric iteration that
  got here, measured honestly: the original rubric scored 0.76 and its
  misses showed the judge grading site compliance instead of the
  explanation; a rubric that decouples the two scores 0.8095;
  per-rule-checklist and few-shot variants both scored **worse** (0.62
  each; llama3.2:3b over-fails on rule checklists) and were reverted.
  Known residual weaknesses from the calibration misses: it sometimes
  accepts a bare verdict restatement ("Compliant.") or a
  verdict-contradicting fabrication, and sometimes rejects terse
  adequate explanations of negative verdicts. Nearly every judged
  outcome lands `grey_true`/`grey_false` (non-unanimous votes): one of
  the three seeds is noisy, the majority filters it, and the grey
  marking keeps that visible rather than laundering it into full-
  confidence `true`/`false`.
- **`not_judged` is not a judged outcome**: an outcome with no
  candidate reason (e.g. the kernel's compliant verdicts, whose reason
  is legitimately null) gets no judge call and is counted under
  `not_judged` in the `explanation_adequacy` bucket, never as a judge
  verdict. A judge call that produces no usable majority (all samples
  unparseable, or a tie) is `judge_unparseable`, its own count, never a
  silent negative vote. A missing or empty calibration set is a hard
  error: it never defaults to agreement 1.0.

## The Decide-axis condition roster

`llm_only_{freeform,structured,reasoning,self_check}` (the FR-018
ladder; all five prompts live under `prompts/`, FR-022, including
`llm_with_decide_tool`'s; all four ladder prompts describe
`cannot_evaluate` as a valid answer and render the FULL requirement:
kind, clause, entity, measured attribute / evidence kind, threshold,
the same fields `bin/decide` receives, no more, no less),
`decide_kernel` (calls the real `bin/decide` binary as a subprocess,
never a Python reimplementation of `Decide.evaluate`), and
`llm_with_decide_tool` (FR-021: has `decide_kernel` as a tool, must
explain the result in its own words; this is the only Decide-axis
condition that carries a tool-trust/override figure, computed
mechanically per `data-model.md`'s rule, not judged).

Run provenance (model under test, judge model, temperatures, seed) is
defined once, in `ollama_client.py`, and imported by `run.py` and every
condition module, never repeated as literals. The report's top-level
`run_metadata` carries it all, plus a `prompt_versions` registry
mapping every prompt-text hash to its file under `prompts/`, so each
outcome's `prompt_version` is traceable to exact prompt text. (It is a
top-level key; an earlier revision smuggled it into `per_condition`
as a fake `_run_metadata` condition.) Rates in the report are rounded
to 4 places; `consistency_rate` was renamed `accuracy` (it pools
success across repeated samples; it never measured consistency) and,
like the cross-sample `confidence_interval`, only appears at
`samples_per_scenario >= 3`.

## Why a 100% kernel score is the expected outcome, and what a tautology would actually look like

Every scenario's `ground_truth` in `scenarios/decide/*.json` was
authored by hand, reading the clause and evidence directly, **never**
by running `decide.ml` (`ground_truth_source` on every scenario says
so). The seed set deliberately includes the five adversarial shapes
FR-017 requires (`unit_variant`, `boundary_equality`, `polarity`,
`duplicate_evidence`, `wrong_entity`) for both requirement kinds, two
of which (`duplicate_evidence`, `wrong_entity`) are direct regression
tests for real bugs found and fixed in `decide.ml`.

Given independent authorship, a deterministic kernel scoring 100% on
the unambiguous (`adversarial_kind: "none"`) subset is correct
behavior, and `tests/test_no_tautology.py` asserts it as a positive:
a drop below 100% there means a kernel or scenario regression. The
tautology alarm points the other way: if a bare **LLM-only** rung also
scores ≥98% across the **adversarial** subsets (the cases that exist
because unaided models get them wrong), the test fails and tells you to
audit scenario authorship for ground-truth leakage before publishing.
An earlier revision asserted the kernel must score *below* 98% on the
easy subset, red by construction for a correct kernel, which is a
check in the wrong direction, not a safeguard.

## Case-axis results (specs/005-bench-of-benchmarks)

`python run.py --axis case` runs the one real Case, HVAC CITS 115's
six field-verifiable clauses (HVAC.1/2/3/4/6/8) against the real site
fixture `datacenter01.lp`, through the real `bin/decide` (per
requirement instance) and the real `bin/decide-solve` (the new CLI this
feature adds for `Solve.plan_evidence_capture`, which had no process
boundary before). HVAC.5/7/9 are excluded by name (process-only, needs
a site-specific reference value, and photo-quality respectively; none
are field-grounding concerns). Decide's `cannot_evaluate`-for-missing-
evidence subset (3 of 15 requirement instances) becomes Plan's real
open-requirement input, not a separately-reported figure. Every stage
boundary gets its own recorded `StageOutcome`, compared only against
that stage's own independently-authored expected value
(`cases/hvac_cits_115.py`); when a Case's final result diverges, a
backward walk over `["extract", "ground", "decide", "plan"]` names the
first stage that actually diverged, with the specific actual-vs-expected
values, proven correct in both directions (and against three edge
cases: full agreement, a trivially empty plan, and a Case whose own
authored expectations contradict each other) by
`tests/test_case_attribution.py`'s constructed-divergence fixtures,
never only by inspecting the one real Case, which currently reports
full agreement end to end.

## Running it

```bash
cd benchmarks/grounding
uv sync             # deps only (pyproject sets package = false); `mise run setup` at the repo root also does this
mise run build      # from the repo root, first
.venv/bin/python run.py --axis decide
.venv/bin/python run.py --axis case    # no Ollama needed: both stages are real deterministic kernels
.venv/bin/python -m pytest tests/
```

`--axis decide` and `--axis case` are implemented: `--axis infer` and
`--axis solve` exit nonzero with an error naming this caveat until
those axes exist.

Requires a local Ollama server (`ollama serve`) with `qwen2.5:7b`
(model under test) and `llama3.2:3b` (judge) pulled. Local models are
what satisfy FR-019's distinct-judge-model-family requirement at zero
cost and no external API key.

A decide run is crash-resilient: every completed (condition, scenario)
outcome is appended to `checkpoint-decide.jsonl` as it's produced, and
a rerun resumes past completed pairs (the checkpoint is deleted once
the report is written). Ollama calls retry transient failures
(connection errors/timeouts/5xx) up to 3 times with backoff and cap
generation at 1024 tokens. A content-keyed response cache was
considered and skipped: the only rerun cost it would save is the one
the checkpoint already avoids. Each run also re-measures judge–human
agreement on the calibration set first and withholds judged grading
for the whole run if it lands under the 0.80 floor.

## What's incomplete (left honestly unfinished, not silently skipped)

- **Judge headroom**: judged grading is re-enabled at a measured
  agreement of 0.8095, barely over the 0.80 floor, with the residual
  weaknesses listed in the grading section. A stronger local judge
  model from a non-Qwen family would likely raise it; `llama3.2:3b` is
  what's pulled, and every stronger rubric variant tried measured worse
  (0.62–0.76, figures above).
- **Infer axis** (`llm_only`/`llm_only_full_history`/`rag`/`naive_kv`/
  `fact_log`): not implemented. `python run.py --axis infer` exits
  with an error naming this caveat (FR-012) rather than faking a result.
  `fact_log` is additionally blocked on `001-fact-grounding-log`'s
  `gantry-mcp` binary, which didn't exist yet as of this pass.
- **Solve axis**: not implemented beyond the blocked-report path, same
  reasoning: genuinely blocked on `lib/reasoning_backend` being wired
  into `Core.invoke_backend`. This is a *different* capability from the
  Case axis's real Plan stage below: "Solve axis" names this still-
  blocked generic backend-wiring concern (specs/002), never
  `Solve.plan_evidence_capture` (specs/004, real since this pass's Case
  axis), to avoid exactly the terminology collision that distinction
  invites.
- **Case axis's own gaps** (specs/005-bench-of-benchmarks): Extract and
  Ground stay `blocked` with a named reason in every `StageOutcome`;
  wiring either for real is separate, later work. `bin/decide-solve`
  exposes only `plan_evidence_capture`; `Solve.check_soundness` has no
  CLI boundary (its `range_clearance` coverage is tested directly at
  the OCaml/`dune runtest` level instead,
  `test_solve_soundness_range_clearance.ml`). Only one real Case
  (`hvac_cits_115`) is authored; a second (the Level 3 DC power
  guideline, CrimpAnalysis's PUB 77355) would need no redesign but
  isn't built here. No crash-resume checkpoint for `--axis case`: a
  Case run is a handful of local kernel subprocess calls, not a multi-
  minute LLM ladder.
- **FR-024's full statistical rigor** (`samples_per_scenario >= 3` as
  the *default*, not an opt-in): the harness supports k≥3 and computes
  a Wilson interval + consistency rate when it's used (`report.py`),
  but the published run uses k=1: 16 scenarios × 6 conditions × k≥3
  on local 7B models is a 20-30+ minute run. The mechanism is real and
  tested; the *default* invocation doesn't yet exercise it at full k.
- **Cross-axis `test_determinism.py`**: scoped to `decide_kernel` only
  (a subprocess call, genuinely cheap to re-run), not the full LLM
  ladder; FR-009 only requires determinism of the mechanically-graded
  majority, and re-running the LLM conditions twice per test pass would
  turn a sub-second suite into a multi-minute one for a guarantee FR-009
  never asked them to meet.
