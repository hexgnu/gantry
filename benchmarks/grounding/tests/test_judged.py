"""The judge path. Every test here runs with a mocked `generate`, no
Ollama call; what's under test is vote parsing (an explicit unparseable
outcome, never a silent negative vote), k validation, aggregation
(not_judged vs judged vs judge_unparseable), and the calibration
loader's hard-error-on-missing behavior."""

from __future__ import annotations

import json

import pytest

import grading.judged as judged
from grading.judged import (
    _parse_vote,
    compute_judge_human_agreement,
    judge_explanation_adequacy,
    load_judge_calibration_set,
)
from models import Scenario
from ollama_client import GenerateResult


def _scenario() -> Scenario:
    return Scenario(
        id="s",
        axis="decide",
        category="judge-test",
        setup={
            "requirement": {"clause": "1.1 HVAC clearance - minimum 5.0 ft"},
            "evidence": [{"entity": "job_1", "attribute": "clearance_ft", "value": "3.5"}],
        },
        ground_truth={"verdict": "non_compliant"},
        adversarial_kind="none",
        ground_truth_source="test fixture, authored independently of the kernel",
    )


def _fake_generate(texts: list[str]):
    """Returns a generate() stand-in that serves `texts` in order."""
    remaining = list(texts)

    def fake(model: str, prompt: str, temperature: float = 0.0, seed: int = 0) -> GenerateResult:
        return GenerateResult(text=remaining.pop(0), prompt_tokens=10, completion_tokens=5,
                              latency_ms=1, cost_usd=0.0)

    return fake


# --- _parse_vote -----------------------------------------------------------

PARSE_CASES = [
    ('{"adequate": true}', "adequate"),
    ('{"adequate": false}', "inadequate"),
    ('Some reasoning first.\n{"adequate": false}', "inadequate"),
    # last JSON object wins (final-line convention)
    ('{"adequate": true} ... on reflection {"adequate": false}', "inadequate"),
    # string-typed booleans are normalized, not dropped
    ('{"adequate": "true"}', "adequate"),
    # bare final token fallback
    ("true", "adequate"),
    ("False.", "inadequate"),
    # a line CONTAINING the token is not the token, and parse failure is
    # an explicit unparseable, never a silent inadequate vote
    ("not true", "unparseable"),
    ("the candidate reason is adequate", "unparseable"),
    ('{"adequate": "maybe"}', "unparseable"),
    ('{"verdict": "compliant"}', "unparseable"),
    ("", "unparseable"),
]


@pytest.mark.parametrize(("text", "expected"), PARSE_CASES)
def test_parse_vote(text, expected):
    assert _parse_vote(text) == expected


# --- judge_explanation_adequacy -------------------------------------------

def test_k_below_one_is_an_error():
    with pytest.raises(ValueError):
        judge_explanation_adequacy(_scenario(), "a reason", k=0)
    with pytest.raises(ValueError):
        judge_explanation_adequacy(_scenario(), "a reason", k=-3)


def test_no_candidate_reason_means_no_judge_call(monkeypatch):
    def explode(*args, **kwargs):  # noqa: ANN002, ANN003
        raise AssertionError("judge must not be called without a candidate reason")

    monkeypatch.setattr(judged, "generate", explode)
    result = judge_explanation_adequacy(_scenario(), None, k=3)
    assert result.status == "not_judged"
    assert result.classification is None
    assert result.prompt_tokens == 0


def test_unanimous_and_split_votes(monkeypatch):
    monkeypatch.setattr(judged, "generate", _fake_generate(['{"adequate": true}'] * 3))
    result = judge_explanation_adequacy(_scenario(), "r", k=3)
    assert (result.status, result.classification) == ("judged", "true")

    monkeypatch.setattr(judged, "generate",
                        _fake_generate(['{"adequate": true}', '{"adequate": true}', '{"adequate": false}']))
    result = judge_explanation_adequacy(_scenario(), "r", k=3)
    assert (result.status, result.classification) == ("judged", "grey_true")

    monkeypatch.setattr(judged, "generate", _fake_generate(['{"adequate": false}'] * 3))
    result = judge_explanation_adequacy(_scenario(), "r", k=3)
    assert (result.status, result.classification) == ("judged", "false")


def test_all_unparseable_is_judge_unparseable_not_a_negative_verdict(monkeypatch):
    monkeypatch.setattr(judged, "generate", _fake_generate(["garbage", "more garbage", "???"]))
    result = judge_explanation_adequacy(_scenario(), "r", k=3)
    assert result.status == "judge_unparseable"
    assert result.classification is None, "unparseable judge output must never become an inadequate verdict"
    assert result.votes_unparseable == 3


def test_parseable_tie_is_judge_unparseable(monkeypatch):
    monkeypatch.setattr(judged, "generate",
                        _fake_generate(['{"adequate": true}', '{"adequate": false}', "garbage"]))
    result = judge_explanation_adequacy(_scenario(), "r", k=3)
    assert result.status == "judge_unparseable"
    assert result.classification is None


def test_majority_with_one_unparseable_is_grey_not_full_confidence(monkeypatch):
    monkeypatch.setattr(judged, "generate",
                        _fake_generate(['{"adequate": true}', '{"adequate": true}', "garbage"]))
    result = judge_explanation_adequacy(_scenario(), "r", k=3)
    assert (result.status, result.classification) == ("judged", "grey_true")


def test_judge_prompt_never_contains_ground_truth_reason():
    """Leakage guard: the judge grades against scenario FACTS, never the
    reference reason text."""
    scenario = _scenario()
    scenario.ground_truth["reason"] = "SENTINEL-REFERENCE-REASON"
    prompt = judged.build_judge_prompt(scenario, "candidate text")
    assert "SENTINEL-REFERENCE-REASON" not in prompt
    assert "candidate text" in prompt
    assert "non_compliant" in prompt  # the correct verdict IS a scenario fact
    assert "clearance_ft" in prompt


# --- calibration -----------------------------------------------------------

def test_missing_calibration_file_is_a_hard_error(monkeypatch, tmp_path):
    monkeypatch.setattr(judged, "CALIBRATION_PATH", tmp_path / "nope.json")
    with pytest.raises(FileNotFoundError):
        load_judge_calibration_set()


def test_empty_calibration_is_a_hard_error_never_agreement_one(monkeypatch, tmp_path):
    empty = tmp_path / "judge_calibration.json"
    empty.write_text(json.dumps({"provenance": "x", "cases": []}))
    monkeypatch.setattr(judged, "CALIBRATION_PATH", empty)
    with pytest.raises(ValueError):
        load_judge_calibration_set()


def test_empty_calibration_set_agreement_raises():
    with pytest.raises(ValueError):
        compute_judge_human_agreement([])


def test_calibration_set_is_balanced_and_large_enough():
    cases = load_judge_calibration_set()
    judgeable = [c for c in cases if c["candidate_reason"]]
    assert len(judgeable) >= 20, "calibration needs 20+ judgeable labeled cases"
    adequate = sum(1 for c in judgeable if c["human_label_adequate"])
    inadequate = len(judgeable) - adequate
    assert min(adequate, inadequate) >= len(judgeable) * 0.35, (
        f"calibration labels unbalanced ({adequate} adequate / {inadequate} inadequate): "
        "a lopsided set lets a constant-output judge pass the floor"
    )
    assert any(c["candidate_reason"] is None for c in cases), (
        "calibration must include null-reason cases exercising the not_judged path"
    )


def test_agreement_counts_unparseable_as_disagreement(monkeypatch):
    cases = [
        {"scenario": _scenario(), "candidate_reason": "r1", "human_label_adequate": True},
        {"scenario": _scenario(), "candidate_reason": "r2", "human_label_adequate": False},
        {"scenario": _scenario(), "candidate_reason": None, "human_label_adequate": False},
    ]
    # r1: unanimous adequate (agrees). r2: all garbage -> judge_unparseable
    # (counts as disagreement). Null case excluded from the denominator.
    monkeypatch.setattr(judged, "generate",
                        _fake_generate(['{"adequate": true}'] * 3 + ["garbage"] * 3))
    assert compute_judge_human_agreement(cases, k=3) == pytest.approx(0.5)
