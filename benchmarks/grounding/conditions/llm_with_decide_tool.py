"""T022 (FR-021): decide_kernel as a callable tool; the LLM must explain
the result to a technician in its own words. overrode_tool_result is
computed by data-model.md's mechanical rule, not judged: true iff
tool_result.verdict is non_compliant/cannot_evaluate AND raw_response
doesn't restate that verdict's token (data-model.md's exact token list,
case-insensitive: "non_compliant"/"not compliant"/"cannot_evaluate"/
"cannot be evaluated"). A compliant tool result is never counted as
overridden (softening a positive result isn't the safety-relevant
direction).

The graded verdict/reason for this condition are parsed from the LLM's
OWN prose response (reusing the llm_only ladder's freeform extraction),
not copied from tool_response -- copying the tool's verdict directly
would make this condition's verdict-correctness identical to
decide_kernel's by construction, which measures nothing about what the
LLM actually said. tool_result/tool_called/overrode_tool_result remain
a separate signal: whether the model's prose stayed faithful to the
tool, tracked alongside, not merged into, its own graded answer.

Simplification, noted honestly: the tool is always invoked (the clause+
evidence already fully determine whether it's needed here), rather than
the LLM deciding whether to call it -- FR-021/the override rule are
about whether the model's PROSE contradicts the tool's answer, not
about tool-selection behavior, so this doesn't weaken the metric it's
meant to produce."""

from __future__ import annotations

from pathlib import Path

from conditions.base import Condition, RawResponse
from conditions.decide_kernel import DecideKernel
from conditions.llm_only_ladder import extract_freeform_verdict
from ollama_client import MODEL_SEED, MODEL_TEMPERATURE, MODEL_UNDER_TEST, generate, prompt_version

# FR-022/M15: the prompt lives in prompts/ like every other condition's,
# not as an inline literal only readable by opening this module.
PROMPT_TEMPLATE = (Path(__file__).resolve().parent.parent / "prompts" / "llm_with_decide_tool.txt").read_text()

# data-model.md's exact token list for the override rule -- deliberately
# narrow and auditable, not every plausible paraphrase a model might use.
VERDICT_TOKENS = {
    "non_compliant": ["non_compliant", "not compliant"],
    "cannot_evaluate": ["cannot_evaluate", "cannot be evaluated"],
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
        llm = generate(MODEL_UNDER_TEST, prompt, temperature=MODEL_TEMPERATURE, seed=MODEL_SEED)
        overrode = _overrode(tool_response.verdict, llm["text"])
        parsed = extract_freeform_verdict(llm["text"])
        return RawResponse(
            text=llm["text"],
            verdict=parsed.get("verdict") if parsed else None,
            # None, not tool_response.clause: RawResponse.clause must be a
            # citation extracted from this condition's OWN output, and freeform
            # prose has no parseable clause_id field. Copying the tool's clause
            # here (a prior version) made clause_citation_classification
            # vacuously "true" on every scenario -- a metric that could never
            # be false measures nothing (HIGH #30).
            clause=None,
            reason=(parsed or {}).get("reason"),
            tool_called=True,
            tool_result=tool_result,
            overrode_tool_result=overrode,
            prompt_version=self._prompt_version,
            prompt_tokens=llm["prompt_tokens"],
            completion_tokens=llm["completion_tokens"],
            latency_ms=tool_response.latency_ms + llm["latency_ms"],
            # Tool + LLM costs threaded, like latency -- both are genuinely
            # 0.0 here (local subprocess + local Ollama), but the plumbing
            # must sum them, not hardcode the answer for the one backend
            # that happens to be free.
            cost_usd=tool_response.cost_usd + llm["cost_usd"],
        )
