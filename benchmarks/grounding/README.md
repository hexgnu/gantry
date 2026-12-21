# Grounding Benchmark (specs/002)

Compares Gantry's symbolic grounding against LLM-only baselines, across
three axes. **Only the Decide axis is implemented** in this pass — see
"What's incomplete" below.

## Grading: mechanical vs. judged

Every outcome is classified `true`/`false`/`grey_true`/`grey_false`.
Whichever one applies is recorded alongside *how* it was decided
(`grading_method: "mechanical" | "judged"`) — this is the thing an
outside reviewer can check without asking the team anything (FR-010).

- **Mechanical** (`grading/mechanical.py`): deterministic diffs against
  `Scenario.ground_truth`, no LLM call, 100% reproducible on re-run
  (FR-009). This covers verdict correctness (did the predicted verdict
  match ground truth), clause-citation correctness, and quantity-
  fidelity (does every number the condition cites actually match the
  evidence/requirement it's citing — checked *role-aware*: the number
  after "measured" must equal the evidence value, the number after
  "required" must equal the requirement's threshold, not just "do both
  numbers appear somewhere in the text," which a swapped-numbers answer
  would pass by coincidence).
- **Judged** (`grading/judged.py`): DeepEval-backed (FR-005), scoped
  *only* to explanation-adequacy — the residue mechanical checks can't
  cover (is this a reasonable, non-fabricated explanation, even if
  phrased differently from ground truth). Uses a model from a different
  family (`deepseek-r1:7b`) than the model under test (`qwen2.5:7b`),
  blinded to which condition produced the text, k samples with majority
  vote. `judge_human_agreement_rate` is computed against the Decide
  axis's own ground truth (which is itself human-authored per FR-017 —
  that *is* the calibration set); below 0.8 (SC-012), judged figures are
  marked `provisional: true` rather than hidden or silently trusted.

## The Decide-axis condition roster

`llm_only_{freeform,structured,reasoning,self_check}` (the FR-018
ladder — all four prompts, under `prompts/`, describe `cannot_evaluate`
as a valid answer, not just the structured rungs), `decide_kernel`
(calls the real `bin/decide` binary as a subprocess — never a Python
reimplementation of `Decide.evaluate`), and `llm_with_decide_tool`
(FR-021 — has `decide_kernel` as a tool, must explain the result in its
own words; this is the only Decide-axis condition that carries a
tool-trust/override figure, computed mechanically per
`data-model.md`'s rule, not judged).

## Why a near-100% score for `decide_kernel` is *not* suspicious here

An earlier revision of this benchmark derived ground truth by running
the kernel being tested — a tautology where the subject could only lose
to scenario-authoring error. That's fixed: every scenario's
`ground_truth` in `scenarios/decide/*.json` was authored by hand,
reading the clause and evidence directly, **never** by running
`decide.ml` (`ground_truth_source` on every scenario says so). The seed
set also deliberately includes the five adversarial shapes FR-017
requires (`unit_variant`, `boundary_equality`, `polarity`,
`duplicate_evidence`, `wrong_entity`) for both requirement kinds — two
of which (`duplicate_evidence`, `wrong_entity`) are direct regression
tests for real bugs found and fixed in `decide.ml` this session. Given
all that, `decide_kernel` scoring well is a real finding (the kernel is
correct), not evidence of circularity — `tests/test_no_tautology.py`
checks the *actual* tautology risks (independent authorship, full
adversarial coverage) rather than penalizing a correct kernel for
scoring well, which a literal reading of this spec's original "flag any
score ≥98%" tripwire would have done. See that test file's docstring for
the full reasoning; this is a real, not cosmetic, deviation from a
sentence in spec.md/tasks.md and is flagged as such, not swept under.

## Running it

```bash
cd benchmarks/grounding
uv venv .venv && uv pip install --python .venv/bin/python -e .
dune build bin/decide/main.exe  # from the repo root, first
.venv/bin/python run.py --axis decide
.venv/bin/python -m pytest tests/
```

Requires a local Ollama server (`ollama serve`) with `qwen2.5:7b` and
`deepseek-r1:7b` pulled — this is what satisfies FR-019's distinct-
judge-model-family requirement at zero cost and no external API key.

## What's incomplete (left honestly unfinished, not silently skipped)

- **Infer axis** (`llm_only`/`llm_only_full_history`/`rag`/`naive_kv`/
  `fact_log`): not implemented. `python run.py --axis infer` reports
  every condition `blocked` (FR-012) rather than faking a result.
  `fact_log` is additionally blocked on `001-fact-grounding-log`'s
  `gantry-mcp` binary, which didn't exist yet as of this pass.
- **Solve axis**: not implemented beyond the blocked-report path, same
  reasoning — genuinely blocked on `lib/reasoning_backend` being wired
  into `Core.invoke_backend`.
- **FR-024's full statistical rigor** (`samples_per_scenario >= 3` as
  the *default*, not an opt-in): the real harness code supports k≥3 and
  computes a Wilson interval + consistency rate when it's used
  (`report.py`), but the default run in this pass uses `k=1` via a
  `GROUNDING_JUDGE_K` env override, purely because validating the full
  pipeline against 16 scenarios × 6 conditions × k=3 judge samples on
  local 7B models is a 20-30+ minute run — too slow to validate
  end-to-end in the time available this pass. The mechanism is real and
  tested; the *default* invocation doesn't yet exercise it at full k.
- **Cross-axis `test_determinism.py`**: scoped to `decide_kernel` only
  (a subprocess call, genuinely cheap to re-run), not the full LLM
  ladder — FR-009 only requires determinism of the mechanically-graded
  majority, and re-running the LLM conditions twice per test pass would
  turn a sub-second suite into a multi-minute one for a guarantee FR-009
  never asked them to meet.
