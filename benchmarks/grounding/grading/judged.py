"""T008/T023: DeepEval-backed judged grading (FR-005), scoped to
explanation-adequacy residue only -- never clause-citation/quantity-
fidelity, which are mechanical (grading/mechanical.py).

FR-019's judge protocol: a model from a different family than the
model under test (judge=deepseek-r1:7b, model-under-test=qwen2.5:7b),
blinded (the judge never sees which condition produced a reason),
k=3 samples with majority vote, calibrated against the human-labeled
ground truth itself (every Decide-axis scenario's ground_truth_source
is a human label per FR-017 -- that *is* the calibration set).
SC-012: judge_human_agreement_rate < 0.8 marks judged figures
provisional, never silently suppressed or presented at full confidence.
"""

from __future__ import annotations

import os

from deepeval.models.base_model import DeepEvalBaseLLM

# FR-019's real default is k>=3; overridable via env for fast local
# validation runs against a slow local model -- never silently lowered
# in the harness's own default, only via an explicit opt-in knob.
DEFAULT_K = int(os.environ.get("GROUNDING_JUDGE_K", "3"))

from ollama_client import generate, prompt_version

JUDGE_MODEL = "deepseek-r1:7b"  # distinct family from qwen2.5:7b, the model under test
AGREEMENT_FLOOR = 0.8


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


JUDGE_TEMPLATE = (__import__("pathlib").Path(__file__).resolve().parent.parent / "prompts" / "judge.txt").read_text()
JUDGE_PROMPT_VERSION = prompt_version(JUDGE_TEMPLATE)


def _render_evidence(evidence: list) -> str:
    return "\n".join(f"- {e['entity']}.{e['attribute']} = {e['value']}" for e in evidence)


def judge_explanation_adequacy(scenario, candidate_reason: str | None, k: int = DEFAULT_K) -> tuple[str, int]:
    """Returns (classification, votes_true) -- blinded, k-sample majority vote."""
    if not candidate_reason:
        return "grey_false", 0
    gt = scenario.ground_truth
    prompt = JUDGE_TEMPLATE.format(
        clause=scenario.setup["requirement"]["clause"],
        evidence=_render_evidence(scenario.setup["evidence"]),
        ground_truth_verdict=gt["verdict"],
        ground_truth_reason=gt.get("reason", ""),
        candidate_reason=candidate_reason,
    )
    votes = []
    for seed in range(k):
        result = generate(JUDGE_MODEL, prompt, temperature=0.3, seed=seed)
        votes.append("true" in result["text"].strip().lower())
    votes_true = sum(votes)
    majority = votes_true > k / 2
    if votes_true not in (0, k):
        return ("grey_true" if majority else "grey_false"), votes_true  # judge disagreed with itself across samples
    return ("true" if majority else "false"), votes_true


def compute_judge_human_agreement(scenarios, outcomes_by_scenario: dict) -> float:
    """Calibration subset IS the human-labeled ground truth (FR-017) -- agreement
    between the judge's verdict-correctness call and the human label it's grading."""
    agreements = 0
    total = 0
    for scenario in scenarios:
        outcome = outcomes_by_scenario.get(scenario.id)
        if outcome is None or outcome.reason_classification is None:
            continue
        total += 1
        human_would_agree = outcome.predicted_verdict == outcome.actual_verdict
        judge_said_adequate = outcome.reason_classification in ("true", "grey_true")
        if human_would_agree == judge_said_adequate:
            agreements += 1
    return (agreements / total) if total else 1.0
