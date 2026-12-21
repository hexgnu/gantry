"""Thin wrapper over a local Ollama server -- the two distinct model
families (deepseek-r1:7b, qwen2.5:7b) satisfy FR-019's distinct-judge-
model-family requirement at zero cost/no external API dependency.
"""

from __future__ import annotations

import hashlib
import time

import requests

OLLAMA_URL = "http://localhost:11434/api/generate"


def prompt_version(prompt_text: str) -> str:
    return hashlib.sha256(prompt_text.encode()).hexdigest()[:16]


def generate(model: str, prompt: str, temperature: float = 0.0, seed: int = 0) -> dict:
    """Returns {"text", "prompt_tokens", "completion_tokens", "latency_ms", "cost_usd"}."""
    start = time.monotonic()
    resp = requests.post(
        OLLAMA_URL,
        json={
            "model": model,
            "prompt": prompt,
            "stream": False,
            "options": {"temperature": temperature, "seed": seed},
        },
        timeout=180,
    )
    resp.raise_for_status()
    data = resp.json()
    latency_ms = int((time.monotonic() - start) * 1000)
    return {
        "text": data.get("response", ""),
        "prompt_tokens": data.get("prompt_eval_count", 0),
        "completion_tokens": data.get("eval_count", 0),
        "latency_ms": latency_ms,
        "cost_usd": 0.0,  # local inference: a real, reportable zero, not "not tracked"
    }
