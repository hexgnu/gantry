# Phase 1 Data Model: Solve-Stage Wiring

## Entities

### Declared Rule Set

A caller-assembled list of `Decide.requirement` values, said to constitute everything checked under one `rule_set_version`, for the purpose of a soundness check. Not persisted, not a new type beyond `requirement list` plus the version string it's being checked for — per Known Gap #3, this is deliberately the minimum representation this feature's one use case needs, not a general rule-authoring format.

| Field | Type | Notes |
|---|---|---|
| `rule_set_version` | string | Same free-form string `Decide.evaluate` already takes; this feature does not change ADR-0022's content-hash gap. |
| `requirements` | `Decide.requirement list` | The declared set. Order doesn't matter to the check. |

**Validation rules**: non-empty (an empty declared rule set is vacuously sound — allowed, but callers should not expect this to mean anything useful); no validation beyond what `requirement`'s own type already guarantees (e.g. `min_feet` is already a `Core.decimal`, never a raw string that could fail to parse at this layer — that parsing happens upstream of this feature, same as it does for `evaluate` today).

### Rule-Set Soundness Result

| Field | Type | Notes |
|---|---|---|
| `rule_set_version` | string | Which declared set this result is about. |
| `outcome` | `Sound \| Unsound of { counterexample : contradiction }` | Two-case result — FR-001/FR-004. |
| `contradiction` | `Duplicate_clause of { clause : string; conflicting_params : (string * string) list } \| Overlapping_scope of { clause_a : string; clause_b : string; entity_attribute : string * string }` | The specific counterexample (FR-004) — which two declarations disagreed and how, not just a pass/fail bit. |

**Validation rules**: an `Unsound` result always carries a `contradiction`; a `Sound` result never does (matches `Decide.outcome`'s own existing "the reason lives inside the variant case that needs one" shape — no separate optional field that could be set inconsistently).

### Open Requirement

A `Decide.requirement` paired with the evidence set it was checked against, where `Decide.find_value` for its scoping `(entity, attribute)` returned `Error Absent` — i.e. a requirement that is not yet satisfiable because nothing has been captured for it. (A requirement whose evidence is `Error Conflicting` is a different, already-handled case — `Cannot_evaluate` today — and is explicitly excluded from "open" for planning purposes per spec.md's edge cases: conflicting data needs human resolution, not a capture.)

| Field | Type | Notes |
|---|---|---|
| `requirement` | `Decide.requirement` | Reuses the existing type — no new requirement shape. |
| `entity` | string | Carried explicitly alongside `requirement` for the planner's identity check, even though it's also reachable from inside `requirement`'s own variant fields — kept as a first-class field here because the planner's core operation (grouping by `(entity, attribute)`) shouldn't have to pattern-match both `requirement` constructors just to read it back out. |
| `attribute` | string | The `measured_attribute` or `evidence_kind`, read the same way, for the same reason. |
| `valid_window` | `{ asof : float; valid_until : float option }` | Per spec.md's Edge Cases: two Open Requirements can share `(entity, attribute)` but need the fact at non-overlapping points in time (e.g. "measured as of the 2026 inspection" vs. "measured as of the 2027 inspection"). Required, not optional — without it the planner cannot distinguish "the same fact settles both" from "these coincidentally share an attribute name but need different-era evidence," and would wrongly merge the latter. |

**Equivalence rule (feeds FR-006/FR-005)**: two Open Requirements are settleable by the same capture only when their `(entity, attribute)` AND `valid_window` both indicate the same real-world fact would satisfy either — concretely, their windows overlap (`asof`/`valid_until` ranges intersect). Same `(entity, attribute)` with disjoint windows are planned as two independent captures, never merged.

### Evidence-Capture Plan

| Field | Type | Notes |
|---|---|---|
| `captures` | `(string * string) list` | The distinct `(entity, attribute)` pairs the plan recommends actually capturing — FR-005. |
| `settled_by` | map: requirement → `(entity, attribute)` | For every Open Requirement in the input set, which capture (from `captures`) settles it — FR-007. A requirement settled by its own capture maps to that same pair; one settled "for free" maps to a different requirement's capture. |
| `total_captures` | integer | `List.length captures` — exposed directly so a caller doesn't have to recompute it, matching `evidence_plan.available`-style convenience in golden_standards' own `asp/plan.py` (same idea, independently named here). |

**Validation rules**: every Open Requirement in the input set appears as a key in `settled_by` (FR-005's "every requirement in that set becomes settled" is not optional); every value in `settled_by` appears in `captures` (no plan references a capture it didn't actually decide to make).

### Solve Failure

The shared failure shape both new capabilities return instead of a result, reusing `Reasoning_backend.status`'s non-`Ok_result` constructors directly rather than inventing a parallel error type:

| Constructor | When |
|---|---|
| `Unsat` | Genuinely impossible to interpret as a soundness/planning failure for either capability as scoped — included only because `Reasoning_backend.status` already has it; neither `.lp` program this feature adds is expected to ever report it (soundness-checking and set-cover planning are not satisfiability queries that can be UNSAT in a meaningful sense here — document this plainly if `dune runtest` ever actually observes it, rather than silently treating it as a success). |
| `Timeout` | FR-009/SC-004 — the Solve call did not finish within `timeout_s`. |
| `Backend_error` | `clingo` crashed or exited with an unexpected code. |
| `Malformed_response` | `clingo`'s own output didn't parse — same meaning as it already has in `reasoning_demo.ml`. |

**Validation rules**: both `check_soundness` and `plan_evidence_capture`'s return type is `(result, Reasoning_backend.status) result` where the `Ok` case's `status` variant is never `Ok_result` (that's unwrapped into the real `Rule-Set Soundness Result`/`Evidence-Capture Plan` by `lib/decide/solve.ml` itself) — a caller never has to pattern-match `Ok_result` out of an error channel.
