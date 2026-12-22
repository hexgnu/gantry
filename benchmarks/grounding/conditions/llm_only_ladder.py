"""T020: the FR-018 four-rung baseline ladder. All four rungs' prompts
(prompts/llm_only_*.txt) describe cannot_evaluate as a valid answer --
that was the actual bug this task exists to avoid repeating. The four
conditions share this one module (DRY: identical shape from the start,
not a premature abstraction -- they differ only in prompt file and
whether output is freeform or structured)."""

from __future__ import annotations

import json
import re

from conditions.base import Condition, RawResponse
from ollama_client import generate, prompt_version

PROMPTS_DIR = __import__("pathlib").Path(__file__).resolve().parent.parent / "prompts"

MODEL_UNDER_TEST = "qwen2.5:7b"


def _render_evidence(scenario) -> str:  # noqa: ANN001
    return "\n".join(f"- {e['entity']}.{e['attribute']} = {e['value']}" for e in scenario.setup["evidence"])


def _extract_json_verdict(text: str) -> dict | None:
    matches = re.findall(r"\{[^{}]*\}", text, flags=re.DOTALL)
    for candidate in reversed(matches):
        try:
            obj = json.loads(candidate)
            if "verdict" in obj:
                return obj
        except json.JSONDecodeError:
            continue
    return None


def _extract_freeform_verdict(text: str) -> dict | None:
    lowered = text.lower()
    if (
        "cannot_evaluate" in lowered
        or "cannot evaluate" in lowered
        or "can't evaluate" in lowered
        or "not enough evidence" in lowered
        or "insufficient evidence" in lowered
        or "unable to evaluate" in lowered
        or "unable to determine" in lowered
    ):
        verdict = "cannot_evaluate"
    elif (
        "non_compliant" in lowered
        or "non-compliant" in lowered
        or "non compliant" in lowered
        or "not compliant" in lowered
    ):
        verdict = "non_compliant"
    elif "compliant" in lowered:
        verdict = "compliant"
    else:
        return None
    return {"verdict": verdict, "reason": text.strip()}


class LlmOnlyRung(Condition):
    axis = "decide"
    has_tool_trust_metric = False

    def __init__(self, rung: str, structured: bool) -> None:
        self.id = f"llm_only_{rung}"
        self._structured = structured
        self._prompt_template = (PROMPTS_DIR / f"llm_only_{rung}.txt").read_text()
        self._prompt_version = prompt_version(self._prompt_template)

    def run(self, scenario) -> RawResponse:  # noqa: ANN001
        req = scenario.setup["requirement"]
        prompt = self._prompt_template.format(clause=req["clause"], evidence=_render_evidence(scenario))
        result = generate(MODEL_UNDER_TEST, prompt, temperature=0.0, seed=42)
        parsed = (
            _extract_json_verdict(result["text"]) if self._structured else _extract_freeform_verdict(result["text"])
        )
        # clause_id comes from the model's own output (structured rungs ask for
        # it explicitly; freeform has no parseable citation at all, so None --
        # hardcoding req["clause"] here would make clause_citation_classification
        # vacuously true for every response, never actually checking anything.
        return RawResponse(
            text=result["text"],
            verdict=parsed.get("verdict") if parsed else None,
            clause=(parsed or {}).get("clause_id"),
            reason=(parsed or {}).get("reason"),
            prompt_version=self._prompt_version,
            prompt_tokens=result["prompt_tokens"],
            completion_tokens=result["completion_tokens"],
            latency_ms=result["latency_ms"],
            cost_usd=result["cost_usd"],
        )


def all_rungs() -> list[LlmOnlyRung]:
    return [
        LlmOnlyRung("freeform", structured=False),
        LlmOnlyRung("structured", structured=True),
        LlmOnlyRung("reasoning", structured=True),
        LlmOnlyRung("self_check", structured=True),
    ]
