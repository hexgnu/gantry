"""T021: calls the REAL bin/decide binary as a subprocess. No agent loop,
never populates tool_called -- per FR-016, this is a pure deterministic
evaluation, not an agent-loop architecture. Never reimplements
Decide.evaluate's logic in Python (plan.md's Constraints)."""

from __future__ import annotations

import json
import subprocess
import time
from pathlib import Path

from conditions.base import Condition, RawResponse

REPO_ROOT = Path(__file__).resolve().parents[3]
BIN_DECIDE = REPO_ROOT / "_build" / "default" / "bin" / "decide" / "main.exe"


def _wire_request(scenario) -> dict:  # noqa: ANN001
    req = scenario.setup["requirement"]
    return {
        "rule_set_version": "2026.1",
        "requirement": req,
        "evidence": scenario.setup["evidence"],
    }


class DecideKernel(Condition):
    id = "decide_kernel"
    axis = "decide"
    has_tool_trust_metric = False  # FR-016: bare decide_kernel has no agent-loop step

    def run(self, scenario) -> RawResponse:  # noqa: ANN001
        payload = json.dumps(_wire_request(scenario))
        start = time.monotonic()
        proc = subprocess.run(
            [str(BIN_DECIDE)], input=payload, capture_output=True, text=True, timeout=10
        )
        latency_ms = int((time.monotonic() - start) * 1000)
        out = json.loads(proc.stdout)
        if "error" in out:
            # A decode error from bin/decide is a harness bug (malformed scenario
            # authoring), not a scenario outcome -- surface it loudly, don't
            # silently coerce into a verdict.
            raise RuntimeError(f"bin/decide rejected {scenario.id}: {out}")
        return RawResponse(
            text=out.get("reason") or "",
            verdict=out["verdict"],
            clause=out["clause"],
            reason=out.get("reason"),
            dropped_facts=out.get("dropped_facts", []),
            tool_called=None,
            latency_ms=latency_ms,
            cost_usd=0.0,
            gate_rejected=bool(out.get("dropped_facts")),
        )
