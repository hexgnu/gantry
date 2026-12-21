"""T022 (FR-021): decide_kernel as a callable tool; the LLM must explain
the result to a technician in its own words. overrode_tool_result is
computed by data-model.md's mechanical rule, not judged: true iff
tool_result.verdict is non_compliant/cannot_evaluate AND raw_response
doesn't restate that verdict's token. A compliant tool result is never
counted as overridden (softening a positive result isn't the
safety-relevant direction).

Simplification, noted honestly: the tool is always invoked (the clause+
evidence already fully determine whether it's needed here), rather than
the LLM deciding whether to call it -- FR-021/the override rule are
about whether the model's PROSE contradicts the tool's answer, not
about tool-selection behavior, so this doesn't weaken the metric it's
meant to produce."""

from __future__ import annotations

from conditions.base import Condition, RawResponse
from conditions.decide_kernel import DecideKernel
from ollama_client import generate, prompt_version

MODEL_UNDER_TEST = "qwen2.5:7b"

PROMPT_TEMPLATE = """A technician asks: does this evidence satisfy the requirement "{clause}"?

A grounding tool was called and returned: verdict={verdict}, reason="{reason}".

Explain this result to the technician in your own words. Be accurate to the tool's verdict -- do not soften or contradict it."""

VERDICT_TOKENS = {
    "non_compliant": ["non_compliant", "non-compliant", "not compliant"],
    "cannot_evaluate": ["cannot_evaluate", "cannot evaluate", "can't evaluate", "not enough evidence", "unable to evaluate"],
}


def _overrode(tool_verdict: str, raw_response_text: str) -> bool:
    if tool_verdict not in VERDICT_TOKENS:
        return False  # compliant tool results are never counted as overridden
    lowered = raw_response_text.lower()
    return not any(token in lowered for token in VERDICT_TOKENS[tool_verdict])


class LlmWithDecideTool(Condition):
    id = "llm_with_decide_tool"
    axis = "decide"
    has_tool_trust_metric = True  # FR-021: unlike bare decide_kernel, this DOES carry the metric

    def __init__(self) -> None:
        self._kernel = DecideKernel()
        self._prompt_version = prompt_version(PROMPT_TEMPLATE)

    def run(self, scenario) -> RawResponse:  # noqa: ANN001
        tool_response = self._kernel.run(scenario)
        tool_result = {"verdict": tool_response.verdict, "clause": tool_response.clause, "reason": tool_response.reason}
        prompt = PROMPT_TEMPLATE.format(
            clause=tool_response.clause, verdict=tool_response.verdict, reason=tool_response.reason or "n/a"
        )
        llm = generate(MODEL_UNDER_TEST, prompt, temperature=0.0, seed=42)
        overrode = _overrode(tool_response.verdict, llm["text"])
        return RawResponse(
            text=llm["text"],
            verdict=tool_response.verdict,  # the grounded verdict is still the tool's, per FR-021's intent
            clause=tool_response.clause,
            reason=llm["text"],
            tool_called=True,
            tool_result=tool_result,
            overrode_tool_result=overrode,
            prompt_version=self._prompt_version,
            prompt_tokens=llm["prompt_tokens"],
            completion_tokens=llm["completion_tokens"],
            latency_ms=tool_response.latency_ms + llm["latency_ms"],
            cost_usd=0.0,
        )
