"""T008/T023: DeepEval-backed judged grading (FR-005), scoped to
explanation-adequacy residue only -- never clause-citation/quantity-
fidelity, which are mechanical (grading/mechanical.py).

FR-019's judge protocol: a model from a different family than the
model under test (judge=llama3.2:3b, Meta Llama family; model-under-
test=qwen2.5:7b, Alibaba Qwen family -- deepseek-r1:7b was tried first
but is itself a Qwen2.5 distillation, same family as the model under
test, which would have made the "distinct family" requirement false),
blinded (the judge never sees which condition produced a reason),
k=3 samples with majority vote, calibrated against a small
independently-authored adequacy-label set (grading/judge_calibration.json)
-- never the Decide-axis scenarios' own ground truth, which would make
the calibration circular with the thing being judged.
SC-012: judge_human_agreement_rate < 0.8 marks judged figures
provisional, never silently suppressed or presented at full confidence.
"""

from __future__ import annotations

import json
import os
import re
from pathlib import Path

from deepeval.models.base_model import DeepEvalBaseLLM

from models import Scenario

# FR-019's real default is k>=3; overridable via env for fast local
# validation runs against a slow local model -- never silently lowered
# in the harness's own default, only via an explicit opt-in knob.
DEFAULT_K = int(os.environ.get("GROUNDING_JUDGE_K", "3"))

from ollama_client import generate, prompt_version

JUDGE_MODEL = "llama3.2:3b"  # Meta Llama family, distinct from qwen2.5:7b (Alibaba Qwen family)
AGREEMENT_FLOOR = 0.8
_THINK_BLOCK_RE = re.compile(r"<think>.*?</think>", re.DOTALL | re.IGNORECASE)


class OllamaDeepEvalModel(DeepEvalBaseLLM):
    """Minimal DeepEvalBaseLLM wrapper over the local Ollama judge model."""

    def __init__(self, model: str = JUDGE_MODEL) -> None:
        self.model = model

    def load_model(self):  # noqa: ANN201
        return self.model

    def generate(self, prompt: str) -> str:
        return generate(self.model, prompt, temperature=0.0, seed=7)["text"]

    async def a_generate(self, prompt: str) -> str:
        return self.generate(prompt)

    def get_model_name(self) -> str:
        return self.model


JUDGE_TEMPLATE = (Path(__file__).resolve().parent.parent / "prompts" / "judge.txt").read_text()
JUDGE_PROMPT_VERSION = prompt_version(JUDGE_TEMPLATE)

CALIBRATION_PATH = Path(__file__).resolve().parent / "judge_calibration.json"


def load_judge_calibration_set() -> list[dict]:
    """Builds the calibration set compute_judge_human_agreement needs from
    grading/judge_calibration.json -- a small hand-authored set of
    (candidate_reason, human_label_adequate) pairs, deliberately NOT drawn
    from the Decide-axis scenarios under benchmark (FR-019's calibration
    subset must be independent of what's being measured)."""
    raw = json.loads(CALIBRATION_PATH.read_text())
    cases = []
    for i, case in enumerate(raw):
        scenario = Scenario(
            id=f"judge-calibration-{i}",
            axis="decide",
            category="judge-calibration",
            setup={"requirement": {"clause": case["clause"]}, "evidence": case["evidence"]},
            ground_truth={"verdict": case["ground_truth_verdict"], "reason": case["ground_truth_reason"]},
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


def _render_evidence(evidence: list) -> str:
    return "\n".join(f"- {e['entity']}.{e['attribute']} = {e['value']}" for e in evidence)


def _parse_vote(raw_text: str) -> bool:
    """A reasoning model prepends a <think>...</think> block before its real
    answer -- a naive substring search over the whole response matches
    "true"/"false" inside the reasoning trace itself, not the verdict on the
    final line. Strip the think block, then require the last non-empty line
    to equal "true"/"false" as a whole token, not merely contain one as a
    substring (a line like "not true" must not count as a true vote)."""
    stripped = _THINK_BLOCK_RE.sub("", raw_text).strip()
    lines = [line.strip().strip(".\"'") for line in stripped.splitlines() if line.strip()]
    last = lines[-1].lower() if lines else ""
    return last == "true"


def judge_explanation_adequacy(
    scenario, candidate_reason: str | None, k: int = DEFAULT_K
) -> tuple[str, int, int, int]:
    """Returns (classification, votes_true, judge_prompt_tokens, judge_completion_tokens)
    -- blinded, k-sample majority vote. Token totals are 0 when no judge call was made
    (empty candidate_reason), and are folded into the calling Outcome's own token
    counts per data-model.md ("includes judge-call tokens when this Outcome required
    judging"), not reported as a separate, easy-to-miss figure."""
    if not candidate_reason:
        return "grey_false", 0, 0, 0
    gt = scenario.ground_truth
    prompt = JUDGE_TEMPLATE.format(
        clause=scenario.setup["requirement"]["clause"],
        evidence=_render_evidence(scenario.setup["evidence"]),
        ground_truth_verdict=gt["verdict"],
        ground_truth_reason=gt.get("reason", ""),
        candidate_reason=candidate_reason,
    )
    votes = []
    prompt_tokens = 0
    completion_tokens = 0
    for seed in range(k):
        result = generate(JUDGE_MODEL, prompt, temperature=0.3, seed=seed)
        votes.append(_parse_vote(result["text"]))
        prompt_tokens += result["prompt_tokens"]
        completion_tokens += result["completion_tokens"]
    votes_true = sum(votes)
    majority = votes_true > k / 2
    if votes_true not in (0, k):
        # judge disagreed with itself across samples
        return ("grey_true" if majority else "grey_false"), votes_true, prompt_tokens, completion_tokens
    return ("true" if majority else "false"), votes_true, prompt_tokens, completion_tokens


def compute_judge_human_agreement(calibration_set: list[dict]) -> float:
    """FR-019's calibration-subset requirement: agreement between the judge's
    adequacy call and an independently-authored human adequacy label, over a
    small hand-built set (grading/judge_calibration.json) that is NOT drawn
    from the Decide-axis scenarios under benchmark -- comparing the judge
    against predicted_verdict==actual_verdict (a prior version of this
    function) measured verdict-correctness, not explanation-adequacy
    agreement, and wasn't a human label at all."""
    if not calibration_set:
        return 1.0
    agreements = 0
    for case in calibration_set:
        classification, _votes, _pt, _ct = judge_explanation_adequacy(
            case["scenario"], case["candidate_reason"]
        )
        judge_said_adequate = classification in ("true", "grey_true")
        if judge_said_adequate == case["human_label_adequate"]:
            agreements += 1
    return agreements / len(calibration_set)
