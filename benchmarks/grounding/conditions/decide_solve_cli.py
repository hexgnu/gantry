"""Calls the REAL bin/decide-solve binary as a subprocess: the Plan-
stage analog of decide_kernel.py's bin/decide call. No Condition/
Scenario ladder here (unlike decide_kernel.py): the Case axis calls
this once per Case with the real, Decide-derived open-requirement set,
never a per-scenario probe. Never reimplements Solve.plan_evidence_capture
in Python (same discipline decide_kernel.py already follows for
Decide.evaluate)."""

from __future__ import annotations

import json
import subprocess
import time
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
BIN_DECIDE_SOLVE = REPO_ROOT / "_build" / "default" / "bin" / "decide-solve" / "main.exe"


def call_decide_solve(open_requirements: list[dict], *, timeout_s: int) -> tuple[dict, int]:
    """(result, latency_ms). result is the plan dict on success, or the
    {"error": ..., "message": ...} dict on a Solve failure/decode error
    (contracts/solve-cli-contract.md): the caller distinguishes success
    from failure by the "error" key's presence, never by exception."""
    payload = json.dumps({"timeout_s": timeout_s, "open_requirements": open_requirements})
    start = time.monotonic()
    # bin/decide-solve exits nonzero on failures while still writing error JSON
    # to stdout; callers handle that via the "error" key, so no check=True.
    proc = subprocess.run(  # noqa: S603
        [str(BIN_DECIDE_SOLVE)], input=payload, capture_output=True, text=True, timeout=timeout_s + 5, check=False
    )
    latency_ms = int((time.monotonic() - start) * 1000)
    try:
        out = json.loads(proc.stdout)
    except json.JSONDecodeError as e:
        # Not a contract failure (those are always valid JSON on stdout
        # per contracts/solve-cli-contract.md): an uncaught exception
        # in the binary itself prints a bare OCaml backtrace to stderr
        # with empty stdout, which json.loads would otherwise report as
        # an opaque "Expecting value: line 1 column 1", discarding the
        # one piece of information that explains what actually happened.
        raise RuntimeError(
            f"bin/decide-solve produced non-JSON stdout (exit {proc.returncode}): {e}\nstderr: {proc.stderr}"
        ) from e
    return out, latency_ms
