"""Scenario/Condition/Outcome/Run/Report, matching data-model.md exactly.

Python has no sum types without a dependency decision nobody's made, so
axis-conditional fields are plain Optional attributes with validation
enforced in __post_init__ rather than by the type system. That is a
real, named limit (data-model.md's own "Validation rules" sections exist
because of this gap), not assumed solved.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Literal, TypedDict

Axis = Literal["infer", "decide", "solve", "case"]
Classification = Literal["true", "false", "grey_true", "grey_false"]
Verdict = Literal["compliant", "non_compliant", "cannot_evaluate"]
AdversarialKind = Literal["unit_variant", "boundary_equality", "polarity", "duplicate_evidence", "wrong_entity", "none"]
GradingMethod = Literal["mechanical", "judged"]
# "not_judged": no candidate reason existed, so no judge call was made.
# Distinct from "judged" (the judge produced a usable majority) and
# "judge_unparseable" (the judge was called but produced no usable majority).
# None means judged grading was withheld for the whole run.
JudgeStatus = Literal["judged", "not_judged", "judge_unparseable"]


@dataclass
class Scenario:
    id: str
    axis: Axis
    category: str
    setup: dict
    ground_truth: dict
    probe: dict | None = None
    distractors: list | None = None
    adversarial_kind: AdversarialKind | None = None  # Decide axis only
    ground_truth_source: str | None = None  # Decide axis only

    def __post_init__(self) -> None:
        if self.axis == "decide":
            if not self.ground_truth_source:
                raise ValueError(f"{self.id}: Decide-axis scenario missing ground_truth_source")
            if self.adversarial_kind is None:
                raise ValueError(f"{self.id}: Decide-axis scenario missing adversarial_kind")


@dataclass
class Condition:
    id: str
    axis: Axis
    has_tool_trust_metric: bool = False
    runnable: bool = True
    blocked_reason: str | None = None

    def __post_init__(self) -> None:
        if not self.runnable and not self.blocked_reason:
            raise ValueError(f"{self.id}: not runnable but no blocked_reason given")


@dataclass
class Outcome:
    scenario_id: str
    condition_id: str
    raw_response: str
    classification: Classification
    grading_method: GradingMethod
    gate_rejected: bool = False
    # Decide axis only; never merged into classification or each other.
    predicted_verdict: Verdict | None = None
    actual_verdict: Verdict | None = None
    clause_citation_classification: Literal["true", "false"] | None = None
    quantity_fidelity_classification: Literal["true", "false"] | None = None
    reason_classification: Classification | None = None
    # True when judge_human_agreement_rate < AGREEMENT_FLOOR (grading/judged.py)
    reason_provisional: bool = False
    reason_judge_status: JudgeStatus | None = None
    # Only populated when Condition.has_tool_trust_metric is true.
    tool_called: bool | None = None
    tool_result: dict | None = None
    overrode_tool_result: bool | None = None
    # LLM/judge-involving outcomes only; never present for purely mechanical
    # conditions except cost_usd, which is 0.0 (a real number), not absent.
    prompt_version: str | None = None
    prompt_tokens: int | None = None
    completion_tokens: int | None = None
    cost_usd: float = 0.0
    latency_ms: int = 0  # mandatory for every condition, including bare decide_kernel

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
    # Full judge sampling provenance: without k/temperature/seeds in the
    # Run, a judged figure can't be re-derived or even described.
    judge_k: int | None = None
    judge_temperature: float | None = None
    judge_seeds: list[int] | None = None
    embedding_model: str | None = None
    embedding_model_version: str | None = None


class WilsonCI(TypedDict):
    lower: float
    upper: float


class VerdictCorrectness(TypedDict):
    rate: float | None
    correct: int
    n: int
    n_is: str
    wilson_95_ci: WilsonCI


class CostSummary(TypedDict):
    total_cost_usd: float
    total_tokens: int
    mean_latency_ms: float


@dataclass
class Report:
    run_id: str
    per_condition: dict[str, dict] = field(default_factory=dict)
    confusion_matrix: dict[str, dict[str, int]] = field(default_factory=dict)  # Decide axis only
    false_compliant_rate: dict[str, float | None] = field(default_factory=dict)
    false_alarm_rate: dict[str, float | None] = field(default_factory=dict)
    over_abstention_rate: dict[str, float | None] = field(default_factory=dict)
    false_confidence_rate: dict[str, float | None] = field(default_factory=dict)
    # Fraction of a condition's outcomes with no extractable verdict at all.
    # Its own category: an unparseable response is a parsing/format failure,
    # never folded into false_confidence (asserting a wrong verdict); the
    # two demand different fixes.
    unparseable_rate: dict[str, float | None] = field(default_factory=dict)
    reason_correctness: dict[str, dict] = field(default_factory=dict)
    gate_rejection_rate: dict[str, float | None] = field(default_factory=dict)
    cannot_evaluate_rate: dict[str, float | None] = field(default_factory=dict)
    cost_summary: dict[str, CostSummary] = field(default_factory=dict)
    rag_recall_at_k: dict[str, dict] = field(default_factory=dict)
    # Headline per-condition verdict correctness: rate, counts, and a Wilson
    # 95% CI over graded scenario outcomes, emitted at any n (a binomial CI
    # over 16 scenarios is valid; what n means is labeled in the entry).
    verdict_correctness: dict[str, VerdictCorrectness] = field(default_factory=dict)
    # Cross-sample figures, only meaningful at samples_per_scenario >= 3.
    confidence_interval: dict[str, WilsonCI] = field(default_factory=dict)
    # Pooled across samples; was misnamed consistency_rate.
    accuracy: dict[str, float | None] = field(default_factory=dict)
    # Override rate, not "trust": 0.0 = the model never contradicted the
    # tool. Denominator is only the overridable tool results (non_compliant/
    # cannot_evaluate, the ones _overrode can flag); None when there were none.
    # Only has_tool_trust_metric conditions.
    tool_override_rate: dict[str, float | None] = field(default_factory=dict)
    external_benchmark_refs: list[str] = field(default_factory=list)
    condition_status: dict[str, str] = field(default_factory=dict)
    # Run-level provenance (model/judge/prompt-hash registry) stays top-level,
    # never smuggled into per_condition where it reads as a condition.
    run_metadata: dict = field(default_factory=dict)


Stage = Literal["extract", "ground", "decide", "plan"]


@dataclass
class StageOutcome:
    """One stage boundary's real result for one Case run, compared only
    against that stage's OWN expected value from the Case (never another
    stage's actual output, per specs/005-bench-of-benchmarks/research.md
    Decision 5). blocked=True records why a stage with no real
    implementation yet (extract/ground) never produced a comparison,
    rather than a fabricated match/mismatch."""

    case_id: str
    stage: Stage
    blocked: bool = False
    blocked_reason: str | None = None
    requirement_id: str | None = None  # decide stage only
    expected: dict | None = None
    actual: dict | None = None
    matched: bool | None = None  # None iff blocked=True

    def __post_init__(self) -> None:
        if self.blocked:
            if not self.blocked_reason:
                raise ValueError(f"{self.case_id}/{self.stage}: blocked but no blocked_reason given")
            if self.matched is not None or self.expected is not None or self.actual is not None:
                raise ValueError(f"{self.case_id}/{self.stage}: blocked stage must not carry a fabricated comparison")
        elif self.expected is None or self.actual is None or self.matched is None:
            raise ValueError(f"{self.case_id}/{self.stage}: non-blocked stage requires expected/actual/matched")
        if self.stage == "decide" and not self.requirement_id:
            raise ValueError(f"{self.case_id}/decide: requirement_id is required")
        if self.stage == "plan" and self.requirement_id is not None:
            raise ValueError(f"{self.case_id}/plan: requirement_id must be absent (one outcome for the whole Case)")


@dataclass
class AttributionResult:
    """The first stage (pipeline order) whose StageOutcome diverged from
    its own expected value. Absent from a CaseReport entirely when every
    real stage matched: never a fabricated placeholder."""

    case_id: str
    attributed_stage: Stage
    requirement_id: str | None
    expected: dict
    actual: dict


@dataclass
class CaseReport:
    """The Case-axis analog of Report: one real Case's per-stage outcomes
    plus (if any) the attributed failure point. authoring_errors is
    purely additive (validate_case_consistency in report.py) and never
    used to pick a side between a stage's actual output and either of
    the Case's own expected values."""

    case_id: str
    stage_outcomes: list[StageOutcome] = field(default_factory=list)
    attribution: AttributionResult | None = None
    authoring_errors: list[str] = field(default_factory=list)
