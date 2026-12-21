"""T036 (FR-009/SC-005). Scoped to decide_kernel: it's the one condition
genuinely cheap enough to actually re-run on every test pass (a
subprocess call, not a multi-second local-LLM generation) and the one
FR-009 actually requires determinism of -- "mechanically-checkable
ground truth" explicitly excludes judged/LLM outcomes from this bar.
Re-running the full LLM ladder twice per CI pass would turn a
sub-second test suite into a multi-minute one for a guarantee FR-009
never asked LLM conditions to meet; that tradeoff is deliberate, not
an oversight."""

from __future__ import annotations

from conditions.decide_kernel import DecideKernel
from scenarios_loader import load_scenarios


def test_decide_kernel_is_deterministic_across_repeated_calls():
    scenarios = load_scenarios("decide")
    kernel = DecideKernel()
    for scenario in scenarios[:4]:
        first = kernel.run(scenario)
        second = kernel.run(scenario)
        assert first.verdict == second.verdict
        assert first.reason == second.reason
        assert first.clause == second.clause
