"""T008/T023: judged grading (FR-005), scoped to explanation-adequacy
residue only -- never clause-citation/quantity-fidelity, which are
mechanical (grading/mechanical.py). Implemented as direct Ollama calls:
an earlier revision carried a DeepEvalBaseLLM wrapper that nothing ever
handed to a DeepEval metric -- dead ceremony deleted; specs/002 carries
the FR-005 annotation for that decision.

FR-019's judge protocol: a model from a different family than the
model under test (judge=llama3.2:3b, Meta Llama family; model-under-
test=qwen2.5:7b, Alibaba Qwen family -- deepseek-r1:7b was tried first
but is itself a Qwen2.5 distillation, same family as the model under
test, which would have made the "distinct family" requirement false),
blinded (the judge never sees which condition produced a reason, and --
anti-leakage, #11 -- never sees the ground-truth reason text either: it
grades the candidate against the scenario FACTS: clause, evidence,
correct verdict), k-sample majority vote at temperature JUDGE_TEMPERATURE
with seeds 0..k-1, calibrated against a hand-authored adequacy-label set
(grading/judge_calibration.json) that is NOT drawn from the Decide-axis
scenarios under benchmark.

SC-012: judge_human_agreement_rate < AGREEMENT_FLOOR means judged
figures are withheld (run.py), never silently published at full
confidence. A missing or empty calibration set is a hard error, never
an implicit agreement of 1.0.
"""

from __future__ import annotations

import json
import os
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Literal

from models import Classification, JudgeStatus, Scenario
from ollama_client import JUDGE_MODEL, JUDGE_TEMPERATURE, generate, prompt_version
from scenarios_loader import render_evidence

# FR-019's real default is k>=3; overridable via env for fast local
# validation runs against a slow local model -- never silently lowered
# in the harness's own default, only via an explicit opt-in knob.
DEFAULT_K = int(os.environ.get("GROUNDING_JUDGE_K", "3"))

AGREEMENT_FLOOR = 0.8

JUDGE_TEMPLATE = (Path(__file__).resolve().parent.parent / "prompts" / "judge.txt").read_text()
JUDGE_PROMPT_VERSION = prompt_version(JUDGE_TEMPLATE)

CALIBRATION_PATH = Path(__file__).resolve().parent / "judge_calibration.json"

Vote = Literal["adequate", "inadequate", "unparseable"]


@dataclass
class JudgeResult:
    status: JudgeStatus
    classification: Classification | None  # None unless status == "judged"
    votes_adequate: int = 0
    votes_inadequate: int = 0
    votes_unparseable: int = 0
    prompt_tokens: int = 0
    completion_tokens: int = 0


def judge_seeds(k: int) -> list[int]:
    return list(range(k))


def build_judge_prompt(scenario: Scenario, candidate_reason: str) -> str:
    """Scenario FACTS only: clause, evidence, correct verdict. The ground-
    truth reason text is deliberately NOT injected (#11): a judge shown the
    reference wording grades textual similarity to it, which both leaks the
    answer and penalizes legitimate paraphrase."""
    return JUDGE_TEMPLATE.format(
        clause=scenario.setup["requirement"]["clause"],
        evidence=render_evidence(scenario.setup["evidence"]) or "(no evidence on file)",
        ground_truth_verdict=scenario.ground_truth["verdict"],
        candidate_reason=candidate_reason,
    )


def _parse_vote(raw_text: str) -> Vote:
    """The prompt demands {"adequate": true/false} as the final line; the
    last such JSON object wins, with a bare true/false final token accepted
    as a fallback. Anything else is "unparseable" -- an explicit outcome,
    never a silent inadequate vote: a judge whose parse failures all count
    against the candidate biases every adequacy figure downward without
    leaving a trace."""
    decoder = json.JSONDecoder()
    vote: Vote | None = None
    for match in re.finditer(r"\{", raw_text):
        try:
            obj, _end = decoder.raw_decode(raw_text, match.start())
        except json.JSONDecodeError:
            continue
        if not isinstance(obj, dict):
            continue
        value = obj.get("adequate")
        if isinstance(value, str):
            value = {"true": True, "false": False}.get(value.strip().lower())
        if isinstance(value, bool):
            vote = "adequate" if value else "inadequate"
    if vote is not None:
        return vote
    lines = [line.strip().strip(".\"'`") for line in raw_text.splitlines() if line.strip()]
    if lines:
        bare = {"true": "adequate", "false": "inadequate"}
        return bare.get(lines[-1].lower(), "unparseable")
    return "unparseable"


def judge_explanation_adequacy(
    scenario: Scenario, candidate_reason: str | None, k: int = DEFAULT_K
) -> JudgeResult:
    """Blinded k-sample majority vote. No candidate reason means NO judge
    call: status "not_judged", never an inadequate verdict the judge did not
    render. Token totals are folded into the calling Outcome's own counts
    per data-model.md ("includes judge-call tokens when this Outcome
    required judging"), not reported as a separate, easy-to-miss figure."""
    if k < 1:
        raise ValueError(f"judge k must be >= 1, got {k}")
    if not candidate_reason:
        return JudgeResult(status="not_judged", classification=None)
    prompt = build_judge_prompt(scenario, candidate_reason)
    result = JudgeResult(status="judged", classification=None)
    for seed in judge_seeds(k):
        sample = generate(JUDGE_MODEL, prompt, temperature=JUDGE_TEMPERATURE, seed=seed)
        vote = _parse_vote(sample["text"])
        if vote == "adequate":
            result.votes_adequate += 1
        elif vote == "inadequate":
            result.votes_inadequate += 1
        else:
            result.votes_unparseable += 1
        result.prompt_tokens += sample["prompt_tokens"]
        result.completion_tokens += sample["completion_tokens"]
    if result.votes_adequate == result.votes_inadequate:
        # Covers both all-samples-unparseable and a parseable tie: the judge
        # produced no usable majority, which is its own reportable outcome,
        # not a negative verdict.
        result.status = "judge_unparseable"
        return result
    if result.votes_adequate > result.votes_inadequate:
        result.classification = "true" if result.votes_adequate == k else "grey_true"
    else:
        result.classification = "false" if result.votes_inadequate == k else "grey_false"
    return result


def load_judge_calibration_set() -> list[dict]:
    """Builds the calibration set compute_judge_human_agreement needs from
    grading/judge_calibration.json -- a hand-authored set of
    (candidate_reason, human_label_adequate) pairs, deliberately NOT drawn
    from the Decide-axis scenarios under benchmark (FR-019's calibration
    subset must be independent of what's being measured). Missing or empty
    is a hard error: an unmeasurable judge must never default to
    "calibrated"."""
    if not CALIBRATION_PATH.exists():
        raise FileNotFoundError(
            f"{CALIBRATION_PATH}: judge calibration set missing -- judged grading "
            "cannot be calibrated, and an uncalibrated judge must not run (SC-012)"
        )
    raw = json.loads(CALIBRATION_PATH.read_text())
    if not raw.get("cases"):
        raise ValueError(
            f"{CALIBRATION_PATH}: judge calibration set is empty -- empty must never "
            "mean agreement 1.0 (SC-012)"
        )
    cases = []
    for i, case in enumerate(raw["cases"]):
        scenario = Scenario(
            id=f"judge-calibration-{i}",
            axis="decide",
            category="judge-calibration",
            setup={"requirement": {"clause": case["clause"]}, "evidence": case["evidence"]},
            ground_truth={"verdict": case["correct_verdict"]},
            adversarial_kind="none",
            ground_truth_source="human-authored judge-calibration label, independent of the benchmark scenario set",
        )
        cases.append(
            {
                "scenario": scenario,
                "candidate_reason": case["candidate_reason"],
                "human_label_adequate": case["human_label_adequate"],
            }
        )
    return cases


def compute_judge_human_agreement(calibration_set: list[dict], k: int = DEFAULT_K) -> float:
    """FR-019's calibration-subset requirement: agreement between the judge's
    adequacy call and an independently-authored human adequacy label.

    Denominator: the cases with a judgeable (non-null) candidate reason --
    null-reason cases exist to exercise the not_judged path and carry no
    judge output to agree or disagree with. A judge_unparseable outcome on a
    labeled case counts as DISAGREEMENT (no increment): a judge that cannot
    produce a readable verdict on a known case is failing calibration, not
    sitting it out. An empty set raises; it never scores 1.0."""
    judged_cases = [c for c in calibration_set if c["candidate_reason"]]
    if not judged_cases:
        raise ValueError(
            "judge calibration set has no judgeable (non-null-reason) cases -- "
            "agreement cannot be measured, and unmeasured must never pass (SC-012)"
        )
    agreements = 0
    for case in judged_cases:
        result = judge_explanation_adequacy(case["scenario"], case["candidate_reason"], k=k)
        if result.status != "judged":
            continue
        judge_said_adequate = result.classification in ("true", "grey_true")
        if judge_said_adequate == case["human_label_adequate"]:
            agreements += 1
    return agreements / len(judged_cases)
