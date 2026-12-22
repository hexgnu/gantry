# Contract: `bin/decide` Process Boundary

A short-lived subprocess, one invocation per evaluation, stdin-JSON in and stdout-JSON out. This document describes the real, already-built wire contract (`bin/decide/main.ml`), not a planned future one; it is the contract `specs/002-grounding-benchmark`'s `decide_kernel`/`llm_with_decide_tool` conditions are already written against.

**This is the caller-supplied-evidence mode, and that is a feature, not a gap**: `provenance_class` in this payload is caller-declared and trusted, because the CLI is specs/002's deterministic-replay vehicle — the verdict must be a pure function of the payload (`replay.t`), which a store read could not give without snapshotting. The store-backed path, where evidence comes from the fact log with its **enforced effective provenance** (ceilings applied at assert time) and a per-fact audit citation, is the MCP `evaluate` tool (`specs/001-fact-grounding-log/contracts/mcp-tools.md` §`evaluate`). Both surfaces share the same decode/encode (`lib/decide`'s `Wire`) and the same stop-work gate (`Gate.evaluate_gated`), so verdict semantics cannot drift between them; the only difference is where the evidence comes from and who vouches for its provenance. Existing callers (`decide_kernel.py`) need no migration — this wire format is unchanged.

**Fail-closed, by design**: every field below is validated explicitly. A missing, empty, or wrong-JSON-type required field produces a decode error (and nonzero exit), never a silently-defaulted value. This matters specifically because the alternative — defaulting a malformed field instead of rejecting it — produced a real, fabricated, confidently-wrong verdict earlier this session; the fail-closed design is the fix, not an incidental property.

## Input (stdin)

```json
{
  "rule_set_version": "2026.1",
  "evaluated_at": 1797887611.5,
  "requirement": {
    "kind": "min_clearance",
    "clause": "1.1 HVAC clearance",
    "entity": "job_1",
    "measured_attribute": "measured_clearance_ft",
    "min_feet": "5.0"
  },
  "evidence": [
    {
      "entity": "job_1",
      "attribute": "measured_clearance_ft",
      "value": "3.5",
      "value_kind": "num",
      "asserted_by": "technician_42",
      "provenance_class": "measured",
      "asof": 1797887600.0,
      "valid_until": null
    }
  ]
}
```

| Field | Required | Notes |
|---|---|---|
| `rule_set_version` | **yes** | Non-empty string. No default — a missing value is a decode error, never silently `"unversioned"` (fixed this session; see plan.md's ADR-0022 gap note for why this is still free text, not a content hash). |
| `evaluated_at` | no | Epoch float. Defaults to wall-clock `now` if omitted — the one field where an omission is a legitimate default, since it's a timestamp, not replay-sensitive arithmetic. Accepting it on input (rather than always using `now`) is what makes a benchmark harness's determinism tests (specs/002 FR-009/SC-005) possible. **It is also the one timestamp everything else is anchored to**: every evidence item's currency check (`is_current`) runs at `evaluated_at`, never at wall-clock `now` (fixed this session: currency used to be checked at wall-clock while the verdict stamped `evaluated_at`, so replaying a recorded payload after its facts expired changed the verdict). A payload is a pure function of its own contents: replaying it years later produces the identical verdict (`bin/decide/replay.t`). |
| `requirement` | **yes** | Object, one of the two shapes below. |
| `requirement.kind` | **yes** | `"min_clearance"` or `"required_evidence_present"`. Any other value is a decode error (`invalid_requirement_kind`) naming both valid kinds — not a silent fallback. |
| `requirement.clause` | **yes** | Non-empty string. |
| `requirement.entity` | **yes** | Non-empty string. Required on the requirement itself (not inferred from evidence) — this is what makes entity-scoped lookup possible at all; see data-model.md. |
| `requirement.measured_attribute` | **yes, `min_clearance` only** | Which attribute to look up — parameterized, not hardcoded. |
| `requirement.min_feet` | **yes, `min_clearance` only** | A decimal string (e.g. `"5.0"`), never a JSON number — ADR-0022's no-float rule applies to this wire format exactly as much as it does inside `decide.ml`. An unparseable string is a decode error, not silently treated as absent. |
| `requirement.evidence_kind` | **yes, `required_evidence_present` only** | Which attribute to look up. |
| `evidence` | **yes, even if empty** | A JSON array. Must be present — `"evidence": []` for a deliberately-empty case, never an absent key. An absent key is a decode error (fixed this session: a prior revision silently treated an absent key as "legitimately empty," which would have also silently accepted a mis-keyed payload using the old field name as a zero-evidence scenario instead of erroring). |
| `evidence[].entity`/`.attribute`/`.asserted_by`/`.provenance_class` | **yes per item** | Non-empty strings. `provenance_class` must be one of `measured`/`attested`/`derived`/`llm_extracted` — anything else is a decode error, never silently coerced to the lowest-trust class. |
| `evidence[].value` | **yes per item** | Always a JSON string, regardless of `value_kind` — a native JSON boolean/number here is a decode error, not silently reinterpreted. |
| `evidence[].value_kind` | **yes per item** | `"str"`, `"num"`, or `"bool"`. For `"num"`, `value` must parse via the same decimal grammar as `min_feet`. For `"bool"`, `value` must be exactly `"true"` or `"false"` — anything else (including a native JSON `true`) is a decode error, never defaulted to `false`. |
| `evidence[].asof`/`.valid_until`/`.asserted_at` | no | Epoch floats; `asof`/`asserted_at` default to `evaluated_at` (not wall-clock `now` — same replayability rule as the currency check), `valid_until` defaults to unset (never expires). A `valid_until` earlier than `evaluated_at` makes the item stale: it's dropped and reported in `dropped_facts`. |

A malformed or dropped individual evidence item does **not** fail the whole request — it's recorded in the output's `dropped_facts` array and excluded from evaluation. But dropping is **not** drop-and-proceed (FR-005/US1-AC3, fixed this session: a prior revision evaluated whatever survived, so one grounded 6.0ft reading plus one ungroundable reading for the same entity/attribute returned `"compliant"`): a dropped fact that is **relevant to the requirement** — its (entity, attribute) matches (`requirement.entity`, `measured_attribute`) for `min_clearance` or (`requirement.entity`, `evidence_kind`) for `required_evidence_present` — forces the verdict to `cannot_evaluate`, with a `reason` naming each blocking fact and why it was dropped (stop-work default: the fact is pending human review, and the system must never report a less restrictive verdict than reality because a blocking fact hasn't cleared). Relevance is fail-closed: a dropped item whose own `entity`/`attribute` couldn't be decoded can't be proven irrelevant, so it blocks too. Only a drop provably about a *different* (entity, attribute) leaves the verdict untouched — it's still reported in `dropped_facts`, so a `cannot_evaluate` (or any verdict) is traceable to which fact(s) didn't make it through grounding/currency-checking.

## Output (stdout, success)

```json
{
  "verdict": "non_compliant",
  "clause": "1.1 HVAC clearance",
  "reason": "measured clearance 3.5ft is below the required 5.0ft",
  "rule_set_version": "2026.1",
  "evaluated_at": 1797887611.5,
  "dropped_facts": []
}
```

| Field | Notes |
|---|---|
| `verdict` | `"compliant"` \| `"non_compliant"` \| `"cannot_evaluate"`. |
| `clause` | Always present — matches `requirement.clause`. |
| `reason` | `null` for `compliant` (nothing to explain); a specific string otherwise. |
| `rule_set_version` / `evaluated_at` | Echoed from input (or defaulted, for `evaluated_at`). |
| `dropped_facts` | `[{entity, attribute, reason}, ...]` — every evidence item that failed to ground or was stale, with why. Empty array, not absent, when nothing was dropped. |

Exit code `0`.

## Output (stdout, decode failure)

```json
{"error": "missing_field", "message": "rule_set_version is required"}
```

| `error` value | When |
|---|---|
| `decode_failure` | Top-level input isn't valid JSON, or isn't a JSON object. |
| `missing_field` | A required field (at any level) is absent, or `evidence` key is missing entirely. |
| `invalid_field` | A required field is present but empty, wrong JSON type, or (for `min_feet`) not a parseable decimal. |
| `invalid_value` | An `evidence[].value` is the wrong JSON type for its `value_kind`, or doesn't parse/match (`"num"` not a decimal, `"bool"` not exactly `"true"`/`"false"`). |
| `invalid_value_kind` | `evidence[].value_kind` isn't `"str"`/`"num"`/`"bool"`. |
| `invalid_requirement` | `requirement` isn't a JSON object. |
| `invalid_requirement_kind` | `requirement.kind` isn't one of the two known kinds; message names both. |

Exit code `1`. `message` is present whenever there's a specific, human-readable explanation (always, in practice) — the error body is itself the repair signal for whatever's calling this, not just a diagnostic.

## Non-goals of this contract

- **Not MCP.** This is a direct subprocess call, not a tool-server protocol. ADR-0020's MCP surface, when built, fronts this same binary with a shim (research.md) rather than replacing it.
- **Not authenticated/multi-tenant.** Anyone who can exec the binary and write to its stdin can evaluate anything; it has no notion of caller identity beyond whatever `asserted_by` string the caller supplies into the evidence it hands over.
- **Not idempotent in a meaningful sense.** Every call is a pure function of its input (no state to accidentally double-write) — there's no transaction/idempotency-key concept here because there's nothing stateful to protect against a duplicate call.
