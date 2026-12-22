"""The condition interface, contracts/harness-contracts.md §2.

Every condition implements run(scenario) -> RawResponse. Conditions
where Condition.has_tool_trust_metric is true populate tool_called/
tool_result; all others leave those None. Every LLM/judge-involving
condition populates prompt_version/tokens/cost/latency; these are not
optional telemetry.
"""

from __future__ import annotations

from dataclasses import dataclass

from models import Axis, Scenario, Verdict


@dataclass
class RawResponse:
    text: str
    # Decide axis
    verdict: Verdict | None = None
    clause: str | None = None
    reason: str | None = None
    dropped_facts: list | None = None
    # Tool-trust (only when Condition.has_tool_trust_metric is true)
    tool_called: bool | None = None
    tool_result: dict | None = None
    overrode_tool_result: bool | None = None
    # Telemetry: cost_usd/latency_ms always present, never None
    prompt_version: str | None = None
    prompt_tokens: int | None = None
    completion_tokens: int | None = None
    cost_usd: float = 0.0
    latency_ms: int = 0
    gate_rejected: bool = False


class Condition:
    """Base class; concrete conditions override run()."""

    id: str
    axis: Axis
    has_tool_trust_metric: bool = False

    def run(self, scenario: Scenario) -> RawResponse:
        raise NotImplementedError
