"""T004: Scenario/Condition/Outcome/Run/Report, matching data-model.md exactly.

Python has no sum types without a dependency decision nobody's made, so
axis-conditional fields are plain Optional attributes with validation
enforced in __post_init__ rather than by the type system -- a real,
named limit (data-model.md's own "Validation rules" sections exist
because of this gap), not assumed solved.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Literal

Axis = Literal["infer", "decide", "solve"]
Classification = Literal["true", "false", "grey_true", "grey_false"]
Verdict = Literal["compliant", "non_compliant", "cannot_evaluate"]
AdversarialKind = Literal[
    "unit_variant", "boundary_equality", "polarity", "duplicate_evidence", "wrong_entity", "none"
]
GradingMethod = Literal["mechanical", "judged"]


@dataclass
class Scenario:
    id: str
    axis: Axis
    category: str
    setup: dict
    ground_truth: dict
    probe: dict | None = None
    distractors: list | None = None
    adversarial_kind: AdversarialKind | None = None  # Decide axis only, FR-017
    ground_truth_source: str | None = None  # Decide axis only, FR-017

    def __post_init__(self) -> None:
        if self.axis == "decide":
            if not self.ground_truth_source:
                raise ValueError(f"{self.id}: Decide-axis scenario missing ground_truth_source (FR-017)")
            if self.adversarial_kind is None:
                raise ValueError(f"{self.id}: Decide-axis scenario missing adversarial_kind (FR-017)")


@dataclass
class Condition:
    id: str
    axis: Axis
    has_tool_trust_metric: bool = False
    runnable: bool = True
    blocked_reason: str | None = None

    def __post_init__(self) -> None:
        if not self.runnable and not self.blocked_reason:
            raise ValueError(f"{self.id}: not runnable but no blocked_reason given (FR-012)")


@dataclass
class Outcome:
    scenario_id: str
    condition_id: str
    raw_response: str
    classification: Classification
    grading_method: GradingMethod
    gate_rejected: bool = False
    # Decide axis only (FR-020) -- never merged into classification or each other.
    predicted_verdict: Verdict | None = None
    actual_verdict: Verdict | None = None
    clause_citation_classification: Literal["true", "false"] | None = None
    quantity_fidelity_classification: Literal["true", "false"] | None = None
    reason_classification: Classification | None = None
    reason_provisional: bool = False  # SC-012: true when judge_human_agreement_rate < 0.8
    # Only populated when Condition.has_tool_trust_metric is true (FR-007/FR-016/FR-021).
    tool_called: bool | None = None
    tool_result: dict | None = None
    overrode_tool_result: bool | None = None
    # LLM/judge-involving outcomes only (FR-022/FR-023) -- never present for purely
    # mechanical conditions except cost_usd, which is 0.0 (a real number), not absent.
    prompt_version: str | None = None
    prompt_tokens: int | None = None
    completion_tokens: int | None = None
    cost_usd: float = 0.0
    latency_ms: int = 0  # mandatory for every condition, including bare decide_kernel (FR-023)

    def __post_init__(self) -> None:
        if self.overrode_tool_result and not self.tool_called:
            raise ValueError(f"{self.scenario_id}/{self.condition_id}: overrode_tool_result requires tool_called")


@dataclass
class Run:
    run_id: str
    axis: Axis
    model: str
    model_version: str
    outcomes: list[Outcome] = field(default_factory=list)
    condition_status: dict[str, str] = field(default_factory=dict)  # condition_id -> "ran" | "blocked: <reason>"
    temperature: float = 0.0
    seed: int = 0
    samples_per_scenario: int = 1
    judge_model: str | None = None
    judge_model_version: str | None = None
    judge_prompt_version: str | None = None
    judge_human_agreement_rate: float | None = None
    embedding_model: str | None = None
    embedding_model_version: str | None = None


@dataclass
class Report:
    run_id: str
    per_condition: dict = field(default_factory=dict)
    confusion_matrix: dict = field(default_factory=dict)  # Decide axis only
    false_compliant_rate: dict = field(default_factory=dict)
    false_alarm_rate: dict = field(default_factory=dict)
    over_abstention_rate: dict = field(default_factory=dict)
    false_confidence_rate: dict = field(default_factory=dict)
    reason_correctness: dict = field(default_factory=dict)
    gate_rejection_rate: dict = field(default_factory=dict)
    cannot_evaluate_rate: dict = field(default_factory=dict)
    cost_summary: dict = field(default_factory=dict)
    rag_recall_at_k: dict = field(default_factory=dict)
    confidence_interval: dict = field(default_factory=dict)
    consistency_rate: dict = field(default_factory=dict)
    tool_trust_rate: dict = field(default_factory=dict)  # only has_tool_trust_metric conditions
    external_benchmark_refs: list[str] = field(default_factory=list)
    condition_status: dict[str, str] = field(default_factory=dict)
