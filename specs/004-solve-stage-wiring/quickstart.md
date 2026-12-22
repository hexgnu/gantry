# Quickstart: Validating Solve-Stage Wiring

Describes the validation scenarios `bin/spike/decide_solve_demo.ml` and `dune runtest` prove once this feature is implemented — unlike 003's quickstart, nothing below runs yet (no code exists for this feature as of plan.md); this is the target each `tasks.md` task is built toward, not a record of what's already working.

## Prerequisites

- `dune build` from the repo root.
- `clingo` on `PATH` (already provisioned via `mise`'s GitHub-release backend, per the ADR-0023 Clingo spike commit — no new provisioning for this feature).

## Scenario A — a sound rule set passes (User Story 1, acceptance scenario 1)

```sh
dune exec bin/spike/decide_solve_demo.exe -- soundness-sound
```

**Expect**: a declared rule set with two non-conflicting `Min_clearance` requirements (different clauses, different attributes) reports `Sound`.

## Scenario B — a genuinely unsound rule set fails with a real counterexample (acceptance scenario 2)

```sh
dune exec bin/spike/decide_solve_demo.exe -- soundness-unsound
```

**Expect**: a declared rule set with two requirements sharing clause id `"1.1 HVAC clearance"` but different `min_feet` values (`5.0` vs. `6.0`) reports `Unsound (Duplicate_clause { clause = "1.1 HVAC clearance"; conflicting_params = [("min_feet","5.0"); ("min_feet","6.0")] })` — the specific counterexample, not just a failure bit.

## Scenario C — a cached-vs-rechecked version is not re-run (acceptance scenario 3)

Not independently testable at the library level — `lib/decide/solve.ml` has no cache (Known Gap #1 in plan.md). This acceptance scenario becomes testable once a real caller adds the cache above this layer; confirm by inspection today that `check_soundness` has no persistence of any kind.

## Scenario D — Solve backend unavailable surfaces explicitly (acceptance scenario 4)

```sh
PATH=/nonexistent dune exec bin/spike/decide_solve_demo.exe -- soundness-sound
```

**Expect**: `Error Backend_error` (or the equivalent `timeout`-wrapper's own failure, depending on how `Unix.create_process "timeout" ...` reports a missing `clingo`) — never `Ok Sound`.

## Scenario E — three independent open requirements need three captures (User Story 2, acceptance scenario 1)

```sh
dune exec bin/spike/decide_solve_demo.exe -- plan-independent
```

**Expect**: a plan with `total_captures = 3`, each open requirement in `settled_by` mapped to its own distinct capture.

## Scenario F — two open requirements sharing a fact settle together (acceptance scenario 2)

```sh
dune exec bin/spike/decide_solve_demo.exe -- plan-shared-fact
```

**Expect**: two open requirements that both resolve to `("job_7", "measured_clearance_ft")` produce a plan with `total_captures = 1`, and both requirements appear in `settled_by` mapped to that same single capture — the direct analog of kb_asp_ia's own worked example (two cards, one capture).

## Scenario G — planning timeout surfaces explicitly (acceptance scenario 3)

```sh
dune exec bin/spike/decide_solve_demo.exe -- plan-timeout
```

**Expect**: a deliberately tiny `timeout_s` against a large synthetic open-requirement set returns `Error Timeout`, never a partial plan.

## Known-incomplete, named rather than silently passed over

- No `bin/decide`/MCP surface calls either capability — both are exercised only via the spike demo and `dune runtest` (Known Gap #2).
- No cache — Scenario C is not independently testable yet, as above.
- No weighted cost model — every scenario above minimizes capture *count*, not a cost figure (plan.md's Known Gap #4).
