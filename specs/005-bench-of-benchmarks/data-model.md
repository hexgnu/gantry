# Data Model: The Bench of Benchmarks

Extends `benchmarks/grounding/models.py` (specs 002/004's existing `Scenario`/`Condition`/`Outcome`/`Run`/`Report` pattern is unchanged by this feature; everything below is additive).

## `Axis` (extended)

```python
Axis = Literal["infer", "decide", "solve", "case"]
```

`"case"` is new. `"infer"`/`"decide"`/`"solve"` keep their existing, unchanged meanings (see research.md Decision 2).

## `Case`

Not a dataclass with runtime validation beyond construction-time Python: represented as a plain module-level data structure in `cases/hvac_cits_115.py` (research.md Decision 4), conceptually:

| Field | Type | Notes |
|---|---|---|
| `case_id` | `str` | `"hvac_cits_115"`. |
| `source_standard` | `str` | `"HVAC CITS 115"`, for report labeling only. |
| `requirements` | `list[dict]` | Each a `Decide.requirement` JSON shape (`bin/decide`'s existing wire contract, plus `range_clearance` for HVAC.2): one entry per (clause, equipment instance) pair derived from `rules.jsonl` × `datacenter01.lp`. ~15 entries (3 vents × {HVAC.1, HVAC.2, HVAC.4}; 2 units × HVAC.3; 2 controllers × {HVAC.6, HVAC.8}). |
| `evidence` | `dict[str, list[dict]]` | Keyed by requirement id; hand-constructed evidence items per requirement (research.md: synthesized over real equipment, per spec.md's own Assumption, `datacenter01.lp` has no real field observations). |
| `excluded_clauses` | `list[dict]` | `{clause: "HVAC.5", reason: "process_only, no observables"}`, `{clause: "HVAC.7", reason: "needs site-specific IP range, not a fixed constant"}`, `{clause: "HVAC.9", reason: "photo-quality, not a grounding concern"}` (FR-003). |
| `expected_decide` | `dict[str, dict]` | Keyed by requirement id → `{"verdict": ..., "clause": ...}`, authored before any kernel call (FR-017). |
| `expected_plan` | `dict` | `{"total_captures": int, "settled_by": {...}}`, independently authored, optionally cross-checked against kb_asp_ia's real `compli plan` output for `datacenter01.lp` under the same synthesized evidence (FR-001's named exception: recorded once, not re-derived per run). |

**Validation rules**: every `requirements[].clause` not in `excluded_clauses` MUST have a matching key in `expected_decide`. `excluded_clauses` entries MUST each carry a non-empty `reason` (FR-003: "never silently dropped").

## `StageOutcome` (new dataclass in `models.py`)

```python
Stage = Literal["extract", "ground", "decide", "plan"]

@dataclass
class StageOutcome:
    case_id: str
    stage: Stage
    blocked: bool = False
    blocked_reason: str | None = None
    requirement_id: str | None = None   # decide stage only: which requirement this outcome is for
    expected: dict | None = None
    actual: dict | None = None
    matched: bool | None = None         # None iff blocked=True; never a fabricated True/False for a blocked stage
```

**Validation rules** (mirrors `Outcome.__post_init__`'s existing pattern of enforcing axis-conditional invariants in code, not by convention):
- `blocked=True` requires `blocked_reason` non-empty and `matched is None` and `expected is None` and `actual is None`: a blocked stage records *why*, never a fabricated comparison (FR-008, SC-003).
- `blocked=False` requires `expected is not None`, `actual is not None`, and `matched` is a real `bool` (never left `None` for a stage that actually ran).
- `stage == "decide"` requires `requirement_id` non-empty (one `StageOutcome` per requirement instance, FR-005's "one... Outcome per derived requirement"). `stage == "plan"` requires `requirement_id is None` (Plan produces one capture-plan result for the whole Case, not per-requirement).

## `AttributionResult` (new dataclass in `models.py`)

```python
@dataclass
class AttributionResult:
    case_id: str
    attributed_stage: Stage
    requirement_id: str | None   # set when attributed_stage == "decide"
    expected: dict
    actual: dict
```

Present in a `CaseReport` iff at least one real (non-blocked) stage's `StageOutcome.matched` is `False`. Absent entirely (no placeholder, no `"none"` sentinel stage) when every real stage matched: spec.md's own edge case #3, "agreement at every boundary is not silently treated as 'nothing to check.'"

## `CaseReport` (new dataclass in `models.py`, the Case-axis `Report` equivalent)

```python
@dataclass
class CaseReport:
    case_id: str
    stage_outcomes: list[StageOutcome] = field(default_factory=list)
    attribution: AttributionResult | None = None
    authoring_errors: list[str] = field(default_factory=list)
```

Built by `report.py`'s new `build_case_report(case, decide_results, plan_result) -> CaseReport`, living alongside `build_report`, following the same no-fabrication conventions.

`authoring_errors` is populated by a new `validate_case_consistency(case) -> list[str]` check, run first, before any stage comparison: it catches a Case whose own authored expectations contradict each other (spec.md's edge case: e.g. `expected_decide` says a requirement is `non_compliant` or `compliant`, meaning it is already decided and has no business in Plan's open-requirement set at all, yet `expected_plan` nonetheless references it as settled/captured). This is a Case-authoring error, not a pipeline bug (spec.md is explicit that it "must be surfaced as exactly that, not silently resolved in either stage's favor"), so finding one does **not** suppress or alter the normal per-stage `StageOutcome`/`AttributionResult` computation: both run against the real kernel output exactly as they would otherwise; `authoring_errors` is purely additive, naming the contradiction so a reviewer sees it, never used to pick a side.

## Decide-kernel changes (`lib/decide`, OCaml)

| Change | File | Notes |
|---|---|---|
| New `Range_clearance` requirement constructor: `{clause; entity; measured_attribute; min_feet: Core.decimal; max_feet: Core.decimal}` | `decide.ml`/`.mli` | `Decide.evaluate` compliant iff `min_feet <= measured <= max_feet` (FR-002a). |
| `Solve.scope_of` extended | `solve.ml` | Translates `Range_clearance` into ASP facts alongside `Min_clearance`, so `check_soundness`'s overlapping-scope detection covers it too (even though this feature's Case never calls `check_soundness`: FR-002a requires the kind be supported "everywhere `Min_clearance` already is," not conditionally). |
| `soundness.lp` overlap rules extended | `lib/reasoning_backend/decide/soundness.lp` | Same reason as above, plus two cross-kind rules (`min_clearance` vs `range_clearance` over the same scope), found missing by adversarial review: without them, a declared `min_clearance >=5ft` and `range_clearance 2-3ft` over the same `(entity, attribute)` reported `Sound` against real clingo, since the original same-kind-only rules never compare across kinds. |
| `Wire.requirement_of_json` gains `"range_clearance"` | `wire.ml`/`.mli` | `min_feet`/`max_feet` both decimal strings, same ADR-0022 discipline as existing `min_feet`. `verdict_to_json` needed no change: it encodes only the outcome, never the requirement kind. |

## New process boundary: `bin/decide-solve`

See `contracts/solve-cli-contract.md`.
