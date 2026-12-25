# Contract: `bin/decide-solve` Process Boundary (NEW)

A short-lived subprocess, one invocation per planning call, stdin-JSON in and stdout-JSON out, structured identically to `bin/decide/main.ml`'s already-real contract (`specs/003-telecom-field-compliance/contracts/decide-cli-contract.md`), because that shape is already proven as the OCaml↔Python boundary this repo uses. This document describes a binary this feature adds; it does not exist before this feature's tasks run.

**Why this exists**: `Solve.plan_evidence_capture` (spec 004, already built/tested/committed) has no caller-facing boundary today: only `bin/spike/decide_solve_demo.ml`'s five hardcoded subcommands. This feature's harness needs to feed it the real, Decide-derived open-requirement set for one Case run, which a hardcoded demo cannot do. See plan.md's Constitution Check and research.md Decision 1.

**Fail-closed, by design**: same discipline as `bin/decide`: a missing/malformed field is a decode error and nonzero exit, never a silently-defaulted value. A backend failure (`Timeout`/`Backend_error`/`Malformed_response`/`Unsat`) is a distinct, named output, never collapsed into a fabricated empty plan.

## Input (stdin)

```json
{
  "timeout_s": 10,
  "open_requirements": [
    {
      "requirement": {
        "kind": "min_clearance",
        "clause": "1.1 HVAC clearance",
        "entity": "job_1",
        "measured_attribute": "measured_clearance_ft",
        "min_feet": "5.0"
      },
      "entity": "job_1",
      "attribute": "measured_clearance_ft",
      "valid_window": { "asof": 1797887600.0, "valid_until": null }
    }
  ]
}
```

| Field | Required | Notes |
|---|---|---|
| `timeout_s` | **yes** | Positive integer (`> 0`); `0` or negative is `invalid_field`, not silently passed through to the backend as an unbounded-wait-rejected `backend_error`. No default (ADR-0023): a missing value is a decode error, same reasoning as `bin/decide`'s `rule_set_version`. |
| `open_requirements` | **yes, even if empty** | A JSON array of at most 500 items; longer is `invalid_field` (found by load-testing: `evidence_facts`'s O(n²) `same_fact` generation makes an uncapped list a cheap pre-solver DoS, reaching multi-hundred-MB temp files well before `timeout_s` has a chance to fire). `[]` is legal (zero open requirements still produces a trivial empty plan, spec.md's own edge case). An absent key is a decode error, not an implied empty list. Same `bin/decide`-established reasoning: an absent key might mean a caller using a stale field name, not a deliberately empty set. |
| `open_requirements[].requirement` | **yes per item** | Same `requirement` JSON shape as `bin/decide`'s contract, including `range_clearance` (FR-002a). Decoded via the same `Wire.requirement_of_json`, not a second decoder. |
| `open_requirements[].entity` / `.attribute` | **yes per item** | Non-empty strings; the `(entity, attribute)` identity `Solve.plan_evidence_capture` keys equivalence on (`solve.mli`, unchanged by this feature). |
| `open_requirements[].valid_window.asof` | **yes per item** | Epoch float. |
| `open_requirements[].valid_window.valid_until` | no | Epoch float or `null` (never expires). |

## Output (stdout, success)

```json
{
  "total_captures": 1,
  "captures": [["job_1", "measured_clearance_ft"]],
  "settled_by": [
    [
      { "entity": "job_1", "attribute": "measured_clearance_ft" },
      ["job_1", "measured_clearance_ft"]
    ]
  ]
}
```

| Field | Notes |
|---|---|
| `total_captures` | `Solve.plan.total_captures`, unchanged. |
| `captures` | List of `[entity, attribute]` pairs, the minimum capture set. |
| `settled_by` | List of `[{entity, attribute}, [capture_entity, capture_attribute]]` pairs, one per input `open_requirement`, mapping it to the capture that settles it (`Solve.plan.settled_by`, unchanged). |

Exit code `0`.

## Output (stdout, Solve failure: never collapsed into a fabricated plan)

```json
{"error": "timeout", "message": "TIMEOUT"}
```

(`message` is `Reasoning_backend.describe status` verbatim, reused as-is rather than a per-CLI custom string: `"TIMEOUT"` for the `Timeout` case.)

| `error` value | Maps to (`Reasoning_backend.status`, unchanged) |
|---|---|
| `timeout` | `Timeout` |
| `backend_error` | `Backend_error`: includes the `Unix.Unix_error`-wrapped exec failure spec 004 already handles. |
| `malformed_response` | `Malformed_response` |
| `unsat` / `ok_result` | Structurally unreachable for this call (same as the soundness contract notes for its own unreachable cases). If ever observed, it is itself a bug in `Solve.plan_evidence_capture`, not a decode path this CLI needs to interpret. |

Exit code `1`.

## Output (stdout, decode failure)

Same `error`/`message` shape and same taxonomy (`decode_failure`, `missing_field`, `invalid_field`, `invalid_requirement_kind`) as `bin/decide`'s contract, reusing `Jsondec`/`Wire` verbatim, not a parallel decoder with its own error vocabulary.

## Non-goals of this contract

- **Does not expose `check_soundness`.** This feature's Case never calls it; adding it here would be unused surface (plan.md Known Gap #1).
- **Inherits `lib/reasoning_backend`'s documented TRUST ASSUMPTION as-is**: the `clingo` binary is resolved via `GANTRY_CLINGO_PATH` or `PATH`, with no identity verification (`reasoning_backend.mli`). This CLI's own `.lp` program files are resolved relative to the running executable's own location (`Sys.executable_name`), never the caller's current working directory. An earlier revision resolved from `Sys.getcwd ()`, letting a caller invoke this binary from a directory containing its own planted `lib/reasoning_backend/decide/*.lp` files and get a silently-wrong plan with no error, confirmed by reproduction.
- **Does not bound memory/CPU beyond the `open_requirements` length cap above.** A full fix for the underlying race between this CLI's subprocess timeout and `clingo`'s own process lifetime (an orphaned solver process surviving a hard-killed parent) is out of scope here. It is a `lib/reasoning_backend`-level architectural gap predating this feature, named rather than silently worked around.
- **Not MCP, not authenticated**: same non-goals as `bin/decide`'s own contract, for the same reasons.
