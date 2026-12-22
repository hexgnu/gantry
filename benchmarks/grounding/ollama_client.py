"""Thin wrapper over a local Ollama server, and the single source of
truth for run provenance: which model is under test, which model judges,
and the sampling parameters. run.py's Run construction and every
condition module import these from here -- a prior version repeated
"qwen2.5:7b"/0.0/42 as literals in three files, which is exactly how a
report ends up attributing results to the wrong model.

The two distinct model families (qwen2.5:7b under test, llama3.2:3b as
judge -- Meta Llama family, not a Qwen distillation like deepseek-r1:7b)
satisfy FR-019's distinct-judge-model-family requirement at zero cost/no
external API dependency.
"""

from __future__ import annotations

import hashlib
import time

import requests

OLLAMA_URL = "http://localhost:11434/api/generate"

MODEL_UNDER_TEST = "qwen2.5:7b"
MODEL_TEMPERATURE = 0.0
MODEL_SEED = 42
JUDGE_MODEL = "llama3.2:3b"  # Meta Llama family, distinct from qwen2.5:7b (Alibaba Qwen family)
# Judge samples vary by seed, not greedily (k-vote only means anything if the
# samples can differ); recorded in the Run alongside judge_k/judge_seeds.
JUDGE_TEMPERATURE = 0.3

MAX_TRIES = 3
# Caps runaway generations (a 7B model looping on a bad prompt can emit
# until the context fills); far above any real answer in this benchmark.
NUM_PREDICT_CAP = 1024


def prompt_version(prompt_text: str) -> str:
    return hashlib.sha256(prompt_text.encode()).hexdigest()[:16]


def generate(model: str, prompt: str, temperature: float = 0.0, seed: int = 0) -> dict:
    """Returns {"text", "prompt_tokens", "completion_tokens", "latency_ms", "cost_usd"}.

    Retries transient failures (connection errors, timeouts, 5xx) up to
    MAX_TRIES with backoff -- a 96-outcome run dying on one dropped Ollama
    connection at outcome 90 is the failure this exists for. 4xx is NOT
    retried: a bad model name or payload is a harness bug that three
    identical requests won't fix.
    """
    start = time.monotonic()
    payload = {
        "model": model,
        "prompt": prompt,
        "stream": False,
        "options": {"temperature": temperature, "seed": seed, "num_predict": NUM_PREDICT_CAP},
    }
    last_error: Exception | None = None
    for attempt in range(MAX_TRIES):
        if attempt:
            time.sleep(2**attempt)
        try:
            resp = requests.post(OLLAMA_URL, json=payload, timeout=180)
        except requests.RequestException as exc:
            last_error = exc
            continue
        if resp.status_code >= 500:
            last_error = requests.HTTPError(f"HTTP {resp.status_code} from Ollama", response=resp)
            continue
        resp.raise_for_status()
        break
    else:
        raise RuntimeError(f"Ollama call to {model} failed after {MAX_TRIES} tries") from last_error
    data = resp.json()
    latency_ms = int((time.monotonic() - start) * 1000)
    return {
        "text": data.get("response", ""),
        "prompt_tokens": data.get("prompt_eval_count", 0),
        "completion_tokens": data.get("eval_count", 0),
        "latency_ms": latency_ms,
        "cost_usd": 0.0,  # local inference: a real, reportable zero, not "not tracked"
    }
