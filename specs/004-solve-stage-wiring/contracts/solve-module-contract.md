# Contract: `lib/decide/solve.mli` — the OCaml Module Boundary

This feature's only external interface is an OCaml module signature — per Known Gap #2, there is deliberately no CLI/MCP surface yet (no caller needs one; wrapping one prematurely would be the same mistake `bin/decide`'s own history already warns against: build the real thing first, wrap a process boundary around it once a real caller exists). This document is the contract the spike demo (`bin/spike/decide_solve_demo.ml`) and `dune runtest` are written against.

```ocaml
(* lib/decide/solve.mli *)

(* -- Rule-set structural soundness (ADR-0017) -- *)

type contradiction =
  | Duplicate_clause of { clause : string; conflicting_params : (string * string) list }
  | Overlapping_scope of { clause_a : string; clause_b : string; entity : string; attribute : string }

type soundness_result =
  | Sound
  | Unsound of contradiction

val check_soundness :
  rule_set_version:string ->
  Decide.requirement list ->
  timeout_s:int ->
  (soundness_result, Reasoning_backend.status) result

(* -- Minimum-cost evidence-capture planning -- *)

type valid_window = { asof : float; valid_until : float option }

type open_requirement = {
  requirement : Decide.requirement;
  entity : string;
  attribute : string;
  valid_window : valid_window;
}

type plan = {
  captures : (string * string) list;
  settled_by : (open_requirement * (string * string)) list;
  total_captures : int;
}

val plan_evidence_capture :
  open_requirement list ->
  timeout_s:int ->
  (plan, Reasoning_backend.status) result
```

## `check_soundness`

**Input**: a `rule_set_version` label and the full list of `requirement` values declared to constitute that version, plus a mandatory `timeout_s` (no default — ADR-0023).

**Output**:
- `Ok Sound` — no duplicate clause ID with conflicting parameters, no two declarations with overlapping `(entity, attribute)` scope and incompatible logic, found among the declared set.
- `Ok (Unsound contradiction)` — the specific counterexample (FR-004): which clause(s), which conflicting parameters or overlapping scope.
- `Error status` — the Solve call itself didn't complete normally (`Timeout`, `Backend_error`, `Malformed_response`, or the structurally-unreachable-for-this-check `Unsat`/`Ok_result` cases — see data-model.md's Solve Failure entity). **Never** collapsed into `Ok Sound` — a caller that can't tell "we checked and it's fine" from "we couldn't check" is exactly the failure mode ADR-0014/FR-003 forbid.

**Caller obligation**: per FR-003, a caller MUST NOT construct/accept a `Decide.verdict` under a `rule_set_version` whose most recent `check_soundness` call for that version did not return `Ok Sound`. This library does not enforce that itself (it has no notion of "a verdict is about to be constructed" — that's `bin/decide`'s/a future caller's job) — named here as the obligation this contract exists to make checkable, not silently assumed self-enforcing.

## `plan_evidence_capture`

**Input**: the full list of currently-open requirements (per data-model.md's definition — `Absent`, not `Conflicting`), plus a mandatory `timeout_s`.

**Output**:
- `Ok plan` — `captures` is the minimum set of `(entity, attribute)` pairs to go capture; `settled_by` maps every input `open_requirement` to the capture that settles it (FR-005/FR-007). Two open requirements resolving to the identical `(entity, attribute)` **with overlapping `valid_window`s** always appear mapped to the same single capture entry, never duplicated (FR-006, SC-003). Two open requirements sharing `(entity, attribute)` but with disjoint `valid_window`s are never merged, even though their identity otherwise matches (data-model.md's Open Requirement equivalence rule) — this is the one case where same-identity does not imply same-capture.
- `Error status` — same five-way Solve failure shape as above, same non-negotiable distinctness (FR-009/FR-010, SC-004).

**Caller obligation**: this returns a *plan*, never a capture. Acting on it (recording a newly-captured fact) goes through `lib/factlog`'s existing assertion path, unchanged — this contract does not add a second way to write a fact.

## What this contract deliberately does not cover

- No JSON wire shape — there is no subprocess/network boundary for either function; both are plain OCaml library calls within the same process.
- No persistence/caching of `soundness_result` across calls (Known Gap #1) — every call re-runs the Solve query. A future caller that wants "checked once per version" caches the result itself.
- No new requirement kind, no new fact-provenance class, no decision-table/hit-policy representation.
