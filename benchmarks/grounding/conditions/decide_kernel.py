"""Calls the REAL bin/decide binary as a subprocess. No agent loop,
never populates tool_called: this is a pure deterministic evaluation,
not an agent-loop architecture. Never reimplements Decide.evaluate's
logic in Python (plan.md's Constraints)."""

from __future__ import annotations

import json
import subprocess
import time
from pathlib import Path

from conditions.base import Condition, RawResponse
from models import Scenario

REPO_ROOT = Path(__file__).resolve().parents[3]
BIN_DECIDE = REPO_ROOT / "_build" / "default" / "bin" / "decide" / "main.exe"


def _wire_request(scenario: Scenario) -> dict:
    req = scenario.setup["requirement"]
    return {
        "rule_set_version": "2026.1",
        "requirement": req,
        "evidence": scenario.setup["evidence"],
    }


class DecideKernel(Condition):
    id = "decide_kernel"
    axis = "decide"
    has_tool_trust_metric = False  # bare decide_kernel has no agent-loop step

    def run(self, scenario: Scenario) -> RawResponse:
        payload = json.dumps(_wire_request(scenario))
        start = time.monotonic()
        # bin/decide exits nonzero on decode errors while still writing error JSON
        # to stdout; the error branch below handles that, so no check=True.
        proc = subprocess.run(  # noqa: S603
            [str(BIN_DECIDE)], input=payload, capture_output=True, text=True, timeout=10, check=False
        )
        latency_ms = int((time.monotonic() - start) * 1000)
        out = json.loads(proc.stdout)
        if "error" in out:
            # A decode error from bin/decide is a harness bug (malformed scenario
            # authoring), not a scenario outcome: surface it loudly, don't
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
