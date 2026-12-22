"""T020: the FR-018 four-rung baseline ladder. All four rungs' prompts
(prompts/llm_only_*.txt) describe cannot_evaluate as a valid answer --
that was the actual bug this task exists to avoid repeating. The four
conditions share this one module (DRY: identical shape from the start,
not a premature abstraction -- they differ only in prompt file and
whether output is freeform or structured).

The prompt renders the FULL requirement (kind, clause, entity,
measured_attribute/evidence_kind, threshold) -- the same fields
bin/decide receives on its wire request, no more, no less. A prior
version rendered only the clause text, so the LLM rungs never saw
which entity the requirement was about or what the numeric threshold
was: the wrong_entity and unit_variant scenarios were unanswerable for
them by construction, which measured the prompt's omissions, not the
models (CRIT #29)."""

from __future__ import annotations

import json
import re
from pathlib import Path

from conditions.base import Condition, RawResponse
from ollama_client import MODEL_SEED, MODEL_TEMPERATURE, MODEL_UNDER_TEST, generate, prompt_version
from scenarios_loader import render_evidence

PROMPTS_DIR = Path(__file__).resolve().parent.parent / "prompts"


def render_requirement(requirement: dict) -> str:
    return "\n".join(f"- {key}: {value}" for key, value in requirement.items())


def extract_json_verdict(text: str) -> dict | None:
    """Parse the last JSON object in `text` that carries a "verdict" key.

    Uses raw_decode at every '{' rather than a \\{[^{}]*\\} regex -- the
    regex could never match an object containing a nested object (e.g. a
    reason field quoting evidence as JSON), so any nested answer was
    silently unparseable (HIGH #34c). Last match wins: the structured
    prompts ask for the JSON on the final line, after any reasoning.

    The verdict value is normalized through the same token matcher the
    freeform parser uses: a live run produced {"verdict": "can_not_evaluate"},
    which string-equality grading counted as a confident WRONG verdict
    (false_confidence) when the model had in fact abstained -- the same
    parser-manufactured-misclassification family as HIGH #34. A verdict
    value that matches no known token at all becomes None (unparseable
    verdict), never a raw string leaked into the confusion matrix.
    """
    decoder = json.JSONDecoder()
    found = None
    for match in re.finditer(r"\{", text):
        try:
            obj, _end = decoder.raw_decode(text, match.start())
        except json.JSONDecodeError:
            continue
        if isinstance(obj, dict) and "verdict" in obj:
            found = obj
    if found is None:
        return None
    token_match = _VERDICT_TOKEN_RE.fullmatch(str(found["verdict"]).strip())
    found["verdict"] = token_match.lastgroup if token_match else None
    return found


# Order within the alternation matters only at a shared start position:
# the non_compliant arm must consume "non-compliant"/"not compliant"
# before the bare \bcompliant\b arm can see the "compliant" inside it.
# "noncompliant" (no separator) is covered by the optional [\s_-]? --
# the prior parser's token list missed it, fell through to the bare
# "compliant" substring check, and classified an explicit noncompliant
# answer as compliant: a parser-manufactured false-compliant (HIGH #34a).
_VERDICT_TOKEN_RE = re.compile(
    r"(?P<non_compliant>\bnon[\s_-]?compliant\b|\bnot\s+compliant\b)"
    r"|(?P<cannot_evaluate>\bcan[\s_-]?not[\s_-]?evaluate\b|\bcan'?t\s+evaluate\b|\bcan[\s_-]?not\s+be\s+evaluated\b)"
    r"|(?P<compliant>\bcompliant\b)",
    re.IGNORECASE,
)

# Hedges are a FALLBACK, consulted only when no explicit verdict token
# appears anywhere -- the prior parser checked them first, so
# "non-compliant; unable to determine the margin" became cannot_evaluate
# (HIGH #34b).
_HEDGE_PHRASES = [
    "not enough evidence",
    "insufficient evidence",
    "unable to evaluate",
    "unable to determine",
]


def _conclusion(text: str) -> str:
    """The reason a freeform response submits for grading is its final
    paragraph (the conclusion), not the whole response: structured rungs
    submit a short `reason` field, and a judge handed a multi-paragraph
    essay for one condition and a one-line reason for another is grading
    length, not adequacy (#11's length-equalization half). Single-paragraph
    responses are their own conclusion."""
    paragraphs = [p.strip() for p in re.split(r"\n\s*\n", text) if p.strip()]
    return paragraphs[-1] if paragraphs else text.strip()


def extract_freeform_verdict(text: str) -> dict | None:
    last_verdict = None
    for match in _VERDICT_TOKEN_RE.finditer(text):
        last_verdict = match.lastgroup
    if last_verdict is None:
        lowered = text.lower()
        if any(phrase in lowered for phrase in _HEDGE_PHRASES):
            last_verdict = "cannot_evaluate"
    if last_verdict is None:
        return None
    return {"verdict": last_verdict, "reason": _conclusion(text)}


class LlmOnlyRung(Condition):
    axis = "decide"
    has_tool_trust_metric = False

    def __init__(self, rung: str, structured: bool) -> None:
        self.id = f"llm_only_{rung}"
        self._structured = structured
        self._prompt_template = (PROMPTS_DIR / f"llm_only_{rung}.txt").read_text()
        self._prompt_version = prompt_version(self._prompt_template)

    def run(self, scenario) -> RawResponse:  # noqa: ANN001
        prompt = self._prompt_template.format(
            requirement=render_requirement(scenario.setup["requirement"]),
            evidence=render_evidence(scenario.setup["evidence"]),
        )
        result = generate(MODEL_UNDER_TEST, prompt, temperature=MODEL_TEMPERATURE, seed=MODEL_SEED)
        parsed = (
            extract_json_verdict(result["text"]) if self._structured else extract_freeform_verdict(result["text"])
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
