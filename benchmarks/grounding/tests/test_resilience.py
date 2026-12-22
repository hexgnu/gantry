"""#35: per-call retry in ollama_client and checkpoint resume in run.py.
No real Ollama call -- requests.post is monkeypatched."""

from __future__ import annotations

import pytest
import requests

import ollama_client
from models import Outcome
from run import append_checkpoint, load_checkpoint


class _Resp:
    def __init__(self, status_code: int, body: dict | None = None) -> None:
        self.status_code = status_code
        self._body = body or {}

    def raise_for_status(self) -> None:
        if self.status_code >= 400:
            raise requests.HTTPError(f"HTTP {self.status_code}")

    def json(self) -> dict:
        return self._body


def _ok_body() -> dict:
    return {"response": "ok", "prompt_eval_count": 1, "eval_count": 2}


def test_generate_retries_connection_errors_then_succeeds(monkeypatch):
    calls = []

    def flaky(url, json, timeout):  # noqa: A002, ANN001
        calls.append(json)
        if len(calls) < 3:
            raise requests.ConnectionError("dropped")
        return _Resp(200, _ok_body())

    monkeypatch.setattr(ollama_client.requests, "post", flaky)
    monkeypatch.setattr(ollama_client.time, "sleep", lambda s: None)
    result = ollama_client.generate("m", "p")
    assert result["text"] == "ok"
    assert len(calls) == 3


def test_generate_retries_5xx_but_gives_up_after_max_tries(monkeypatch):
    calls = []
    monkeypatch.setattr(ollama_client.requests, "post",
                        lambda url, json, timeout: calls.append(1) or _Resp(503))  # noqa: ARG005
    monkeypatch.setattr(ollama_client.time, "sleep", lambda s: None)
    with pytest.raises(RuntimeError, match="after 3 tries"):
        ollama_client.generate("m", "p")
    assert len(calls) == ollama_client.MAX_TRIES


def test_generate_does_not_retry_4xx(monkeypatch):
    calls = []
    monkeypatch.setattr(ollama_client.requests, "post",
                        lambda url, json, timeout: calls.append(1) or _Resp(404))  # noqa: ARG005
    with pytest.raises(requests.HTTPError):
        ollama_client.generate("nonexistent-model", "p")
    assert len(calls) == 1, "a bad model name is a harness bug, not a transient to retry"


def test_generate_caps_num_predict(monkeypatch):
    seen = {}

    def capture(url, json, timeout):  # noqa: A002, ANN001
        seen.update(json["options"])
        return _Resp(200, _ok_body())

    monkeypatch.setattr(ollama_client.requests, "post", capture)
    ollama_client.generate("m", "p")
    assert seen["num_predict"] == ollama_client.NUM_PREDICT_CAP


def test_checkpoint_roundtrips_outcomes_keyed_by_condition_scenario(tmp_path):
    path = tmp_path / "checkpoint-decide.jsonl"
    outcome = Outcome(
        scenario_id="s1", condition_id="c1", raw_response="text", classification="true",
        grading_method="mechanical", predicted_verdict="compliant", actual_verdict="compliant",
        reason_classification="grey_true", reason_judge_status="judged",
        prompt_tokens=10, completion_tokens=5, latency_ms=3,
    )
    append_checkpoint(path, outcome)
    append_checkpoint(path, Outcome(scenario_id="s2", condition_id="c1", raw_response="",
                                    classification="false", grading_method="mechanical"))
    completed = load_checkpoint(path)
    assert set(completed) == {("c1", "s1"), ("c1", "s2")}
    assert completed[("c1", "s1")] == outcome, "resume must restore the full Outcome, not a lossy subset"


def test_missing_checkpoint_is_empty_not_an_error(tmp_path):
    assert load_checkpoint(tmp_path / "nope.jsonl") == {}
