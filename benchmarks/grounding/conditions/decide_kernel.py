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


def call_decide(payload: dict, *, timeout_s: int = 10) -> tuple[dict, int]:
    """(result, latency_ms), the raw subprocess call shared by
    DecideKernel.run() (one Scenario) and the Case axis's per-requirement
    calls (specs/005-bench-of-benchmarks): result is bin/decide's
    verdict dict on success, or its {"error": ...} dict on a decode
    failure (contracts/decide-cli-contract.md): the caller distinguishes
    by the "error" key's presence, never by exception."""
    payload_json = json.dumps(payload)
    start = time.monotonic()
    # bin/decide exits nonzero on decode errors while still writing error JSON
    # to stdout; callers handle that via the "error" key, so no check=True.
    proc = subprocess.run(  # noqa: S603
        [str(BIN_DECIDE)], input=payload_json, capture_output=True, text=True, timeout=timeout_s, check=False
    )
    latency_ms = int((time.monotonic() - start) * 1000)
    try:
        out = json.loads(proc.stdout)
    except json.JSONDecodeError as e:
        # Not a contract failure (those are always valid JSON on stdout
        # per contracts/decide-cli-contract.md); an uncaught exception
        # in the binary itself would print a bare backtrace to stderr
        # with empty stdout, which json.loads would otherwise report as
        # an opaque "Expecting value: line 1 column 1", discarding the
        # one piece of information that explains what actually happened.
        raise RuntimeError(
            f"bin/decide produced non-JSON stdout (exit {proc.returncode}): {e}\nstderr: {proc.stderr}"
        ) from e
    return out, latency_ms


class DecideKernel(Condition):
    id = "decide_kernel"
    axis = "decide"
    has_tool_trust_metric = False  # bare decide_kernel has no agent-loop step

    def run(self, scenario: Scenario) -> RawResponse:
        out, latency_ms = call_decide(_wire_request(scenario))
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
